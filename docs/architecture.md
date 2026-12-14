# Architecture

This document covers the design of each layer of the landing zone — management hierarchy, networking, identity, CI/CD, and observability. Diagrams reflect the Terraform in this repository. Components that are designed but not built are labelled planned.

---

## Management Group Hierarchy

Policy assignments at the management group configured in `platform/governance` propagate down to all child management groups and subscriptions automatically. The management groups were created outside Terraform; this repository reads them and does not manage them.

```mermaid
graph TD
    TRG["🏢 Tenant Root Group"]
    MG["📁 moshstaq\nManagement Group"]
    PLAT["📁 platform\nShared Infrastructure"]
    WORK["📁 workloads\nApplication Landing Zones"]
    SUB["💳 Azure Subscription"]

    TRG --> MG
    MG --> PLAT
    MG --> WORK
    WORK --> SUB

    POL1["🔒 Policy: Require Environment tag on RGs\n(Audit)"]
    POL2["🔒 Policy: Allowed locations\n(Deny)"]
    POL4["🔒 Policy: Allowed locations for RGs\n(Audit, built-in)"]
    POL3["🔍 Policy: Activity Log diagnostics\n(AuditIfNotExists)"]

    MG -.->|assigned| POL1
    MG -.->|assigned| POL2
    MG -.->|assigned| POL4
    MG -.->|assigned| POL3

    style TRG fill:#f0f0f0,stroke:#999
    style MG fill:#0078D4,color:#fff,stroke:#005a9e
    style PLAT fill:#0078D4,color:#fff,stroke:#005a9e
    style WORK fill:#0078D4,color:#fff,stroke:#005a9e
    style SUB fill:#50e6ff,stroke:#0078D4
    style POL1 fill:#f7630c,color:#fff,stroke:#c45000
    style POL2 fill:#d13438,color:#fff,stroke:#a4262c
    style POL3 fill:#107c10,color:#fff,stroke:#0a5c0a
    style POL4 fill:#f7630c,color:#fff,stroke:#c45000
```

The Activity Log assignment only audits: Terraform in `platform/management` owns the diagnostic setting (see issue #28).

---

## Hub-Spoke Network Topology

The hub VNet is owned by the platform team. Spoke VNets are owned by landing zones. Peering is bi-directional — spoke traffic can reach hub shared services, hub can reach spoke workloads. Both spoke route tables send the other spoke's range to `10.0.3.4` in `snet-nva`. No NVA is deployed by this repository (planned), so cross-spoke traffic has no working next hop today.

```mermaid
graph TB
    subgraph HUB["🌐 Hub VNet — 10.0.0.0/16 (rg-platform-connectivity)"]
        SHARED["snet-shared-services\n10.0.1.0/24"]
        APPGW["snet-appgw\n10.0.2.0/24"]
        NVA["snet-nva\n10.0.3.0/28\nNVA 10.0.3.4: planned"]
    end

    subgraph WORKLOADS["📦 Workloads Spoke — 10.1.0.0/16 (rg-workloads)"]
        COMPUTE["snet-compute\n10.1.1.0/24"]
        CONTAINERS["snet-containers\n10.1.3.0/24"]
        AKS["snet-aks\n10.1.4.0/22"]
    end

    subgraph DATA["🗄️ Data Spoke — 10.2.0.0/16 (rg-data)"]
        DATA_SUBNETS["snet-data-services\n10.2.0.0/24"]
    end

    HUB <-->|"VNet Peering\n(bi-directional)"| WORKLOADS
    HUB <-->|"VNet Peering\n(bi-directional)"| DATA
    WORKLOADS -.->|"UDR 10.2.0.0/16 → 10.0.3.4"| NVA
    DATA -.->|"UDR 10.1.0.0/16 → 10.0.3.4"| NVA

    NSG_CONTAINERS["🛡️ NSG\nnsg-containers"]
    NSG_AKS["🛡️ NSG\nnsg-aks"]

    CONTAINERS --- NSG_CONTAINERS
    AKS --- NSG_AKS

    style HUB fill:#e6f3ff,stroke:#0078D4
    style WORKLOADS fill:#e6ffe6,stroke:#107c10
    style DATA fill:#fff4ce,stroke:#f7630c
    style NSG_CONTAINERS fill:#fff4ce,stroke:#f7630c
    style NSG_AKS fill:#fff4ce,stroke:#f7630c
```

---

## Terraform State Architecture

Each module owns an isolated state file. Only one cross-module reference uses `terraform_remote_state`; the other dependencies are `azurerm` data sources or input variables. Arrows show the direction of the dependency (the module at the tail reads from the module at the head).

```mermaid
graph LR
    subgraph STORAGE["💾 sttfstate7tcl (rg-tfstate)"]
        BS["platform/bootstrap"]
        MGMT["platform/management"]
        CONN["platform/connectivity"]
        GOV["platform/governance"]
        OIDC["platform/identity/github-oidc"]
    end

    CONN -->|"remote state: log_analytics_workspace_id"| MGMT
    OIDC -.->|"data sources: RGs, snet-aks"| CONN
    GOV -.->|"input variable: workspace ID"| MGMT

    style STORAGE fill:#f0f0f0,stroke:#999
    style MGMT fill:#0078D4,color:#fff
    style CONN fill:#0078D4,color:#fff
    style OIDC fill:#0078D4,color:#fff
    style GOV fill:#0078D4,color:#fff
```

> `platform/connectivity` reads `log_analytics_workspace_id` from `platform/management` state to configure NSG diagnostic settings. `platform/identity/github-oidc` looks up the resource groups (and `snet-aks`) with data sources, so they must exist first. `platform/governance` takes the workspace ID as a variable. Apply order: bootstrap, management, connectivity, identity, governance. `platform/bootstrap` uses local state.

---

## Identity & OIDC Authentication

No secrets stored in GitHub. The runner exchanges a short-lived JWT for an Azure access token scoped to specific resources.

```mermaid
sequenceDiagram
    participant GH as GitHub Actions Runner
    participant AAD as Azure AD
    participant ARM as Azure Resource Manager

    GH->>AAD: Request token<br/>(JWT with subject claim)
    Note over GH,AAD: Subject: e.g. environment:azure-production<br/>Audience: api://AzureADTokenExchange

    AAD->>AAD: Validate federated credential<br/>match subject + issuer

    AAD->>GH: Return access token<br/>(short-lived, scoped)

    GH->>ARM: API calls with access token
    ARM->>ARM: Validate RBAC<br/>(scoped to resource groups)
    ARM->>GH: Response
```

### Federated Credential Subjects

This repository uses two identities: an apply identity and a plan identity. Workload repositories each have one identity with three credentials.

| Identity                   | Credential                      | Subject claim                  | Used by                                   |
| -------------------------- | ------------------------------- | ------------------------------ | ----------------------------------------- |
| azure-landing-zone (apply) | `github-environment-production` | `environment:azure-production` | Apply jobs in the `azure-production` environment (CI apply is currently disabled) |
| azure-landing-zone (plan)  | `github-main-branch`            | `ref:refs/heads/main`          | Scheduled drift detection                 |
| azure-landing-zone (plan)  | `github-pull-requests`          | `pull_request`                 | PR plan jobs                              |
| taskflow-platform, stratum-platform | `github-main-branch`, `github-pull-requests`, `github-environment-production` | as named | Workload repository workflows |

A token issued to a PR or scheduled job in this repository can only be exchanged for the plan identity, which has Reader access plus blob access to state. Only a job in the `azure-production` environment can obtain the apply identity. This is enforced by Entra ID's subject matching, not by workflow logic.

---

## CI/CD Pipeline

```mermaid
flowchart TD
    PR["📬 Pull Request Opened"]
    DETECT["🔍 Detect Changed Modules\nterraform-modules.json"]
    PR --> DETECT

    DETECT --> CHECK["✔️ fmt -check + offline validate\nevery changed module"]
    CHECK --> Q{"plan_enabled?"}
    Q -->|"Yes: connectivity, management"| PLAN["⚡ terraform plan\nplan identity (OIDC)"]
    Q -->|"No: governance, github-oidc"| NP["⏸️ NOT PLANNED\nwarning + PR comment\nmanual plan required"]

    PLAN --> COMMENT["💬 One PR comment, updated in place\nplan error fails the check"]
    NP --> COMMENT
    COMMENT --> REVIEW["👀 Peer Review"]
    REVIEW --> MERGE["✅ Merge to Main"]

    MERGE --> NOTE["⚠️ apply_enabled: false for every module\nApply workflow lists 'Manual apply required'\nOperator runs a reviewed plan + apply"]

    DRIFT["🕵️ Drift Detection\nWeekly, Monday 06:00 UTC"]
    DRIFT --> PLAN_ALL["terraform plan\nconnectivity, management"]
    PLAN_ALL --> DIFF{"Non-empty\nplan?"}
    DIFF -->|Yes| ALERT["🚨 GitHub Issue opened\nor updated"]
    DIFF -->|No| OK["✅ No drift detected"]

    style PR fill:#0078D4,color:#fff
    style MERGE fill:#107c10,color:#fff
    style ALERT fill:#d13438,color:#fff
    style OK fill:#107c10,color:#fff
    style DRIFT fill:#8764b8,color:#fff
    style NOTE fill:#fff4ce,stroke:#f7630c
    style NP fill:#fff4ce,stroke:#f7630c
```

---

## Observability Architecture

```mermaid
graph TB
    subgraph SOURCES["📡 Log Sources"]
        ACT["Azure Activity Log\n(platform subscription)"]
        NSG_FLOW["NSG diagnostic logs\n(event + rule counter,\nnsg-containers, nsg-aks)"]
    end

    subgraph PLATFORM["🔍 law-platform (rg-platform-management)"]
        LAW["Log Analytics Workspace\n1GB daily cap"]
    end

    subgraph ALERTS["🚨 Scheduled Query Alerts (KQL)"]
        A1["alert-policy-noncompliance\nSeverity: Warning | PT1H"]
        A2["alert-terraform-apply-failure\nSeverity: Error | PT1H"]
        A3["alert-nsg-deny-spike\nSeverity: Warning | PT15M"]
    end

    AG["📧 ag-platform-alerts\nAction Group\n(email)"]

    ACT -->|"Subscription diagnostic setting\n(activity-logs.tf)"| LAW
    NSG_FLOW -->|"NSG diagnostic settings\n(diagnostics.tf)"| LAW

    LAW --> A1
    LAW --> A2
    LAW --> A3

    A1 --> AG
    A2 --> AG
    A3 --> AG

    style LAW fill:#0078D4,color:#fff
    style AG fill:#107c10,color:#fff
    style A1 fill:#fff4ce,stroke:#f7630c
    style A2 fill:#ffe6e6,stroke:#d13438
    style A3 fill:#fff4ce,stroke:#f7630c
```

---

## Resource Group Layout

| Resource Group             | Tier         | Purpose                                | Lifecycle                                   |
| -------------------------- | ------------ | -------------------------------------- | ------------------------------------------- |
| `rg-tfstate`               | Platform     | Terraform remote state storage         | Permanent                                   |
| `rg-platform-connectivity` | Platform     | Hub VNet, Key Vault private DNS zone   | Permanent                                   |
| `rg-platform-management`   | Platform     | Log Analytics, alerts, backup, budgets | Permanent                                   |
| `rg-workloads`             | Landing Zone | Workloads spoke VNet, NSGs, route table | Permanent                                  |
| `rg-data`                  | Landing Zone | Data spoke VNet, route table           | Permanent                                   |
| `rg-taskflow`              | Landing Zone | Empty boundary for taskflow-platform   | Permanent (boundary) / Ephemeral (contents) |

---

## Design Decisions

### Why hub-spoke over a flat VNet?

Spoke VNets are independently managed — the workloads team controls their address space, subnets, and NSGs without touching platform networking. Adding a second landing zone is a new spoke, not a change to existing infrastructure. The hub provides a single point for shared services and, once the NVA is deployed, inspected inter-spoke routing.

### Why modular state over a single backend?

A monolithic state file means any Terraform operation locks the entire infrastructure. Separate state per module means platform changes don't block workload deployments and vice versa. It also limits the blast radius of a corrupted state file to one module.

### Why OIDC over service principal secrets?

Secrets rotate, get leaked, and require management overhead. OIDC federated credentials are bound to specific GitHub subjects (branch, PR) and issued as short-lived tokens. There is no credential to leak because no credential is stored.

### Why parallel plan, and sequential apply if CI apply is enabled?

Plan operations are read-only against the Azure API and idempotent — parallelising them is safe and speeds up PR feedback. Apply operations have ordering dependencies (management must exist before connectivity can read its state outputs), so the apply workflow is written to run one module at a time in tier order. CI apply is currently disabled for every module.

### Why do all platform modules have apply_enabled: false?

Platform infrastructure is sensitive. Auto-applying connectivity, governance, or identity changes could have wide blast radius — a misconfigured NSG affects all spokes, an identity mistake could lock the pipeline out of itself. Manual apply forces human review of every platform change. Speed is not the priority here. Plans still run in CI for connectivity and management, so reviewers see the proposed change on the PR.
