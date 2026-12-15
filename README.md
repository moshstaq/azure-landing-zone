# Azure Landing Zone

Azure platform foundation built with Terraform. Hub-spoke networking with cross-spoke routing designed to pass through a hub NVA, centralised observability, secretless CI/CD authentication, and a governed identity model for workload repositories. This repository owns the platform layer only — it never deploys application workloads.

[![Terraform](https://img.shields.io/badge/Terraform-1.5+-623CE4?logo=terraform)](https://terraform.io)
[![Azure](https://img.shields.io/badge/Azure-Landing%20Zone-0078D4?logo=microsoft-azure)](https://azure.microsoft.com)
[![CI/CD](https://img.shields.io/badge/CI%2FCD-GitHub%20Actions-2088FF?logo=github-actions)](https://github.com/features/actions)

---

## What This Is

Every resource in this repository is defined in Terraform, every CI/CD workflow authenticates via OIDC with no stored credentials, and the main design decisions are recorded as ADRs.

This repository owns: hub-spoke networking, Azure Policy governance, centralised observability, secretless CI/CD identity, and workload landing zones. What does not live here: application workloads, container deployments, AKS clusters, or any compute that serves an application. Those live in workload repositories that consume this platform's outputs. How they consume them changed over time, see Terraform State Strategy below.

---

## Implementation Status

The status below reflects the Terraform and workflows in this repository. Items marked planned are designed and documented but not built.

| Capability                                                      | Status          | Notes                                                                                   |
| --------------------------------------------------------------- | --------------- | --------------------------------------------------------------------------------------- |
| Remote state: per-module state, versioning, soft delete, lock    | Implemented     | `platform/bootstrap`                                                                    |
| Hub-spoke VNets, peering, subnets, NSGs, route tables            | Implemented     | `platform/connectivity`                                                                 |
| Key Vault private DNS zone linked to the workloads spoke         | Implemented     | `platform/connectivity/private-dns.tf`                                                  |
| Cross-spoke routing through a hub NVA                            | Partial         | UDRs point at `10.0.3.4`; no NVA is defined in this repository (see Inter-Spoke Routing) |
| Log Analytics, Activity Log export, KQL alerts, budgets, backup  | Implemented     | `platform/management`                                                                   |
| Azure Policy at management group scope (4 assignments)           | Implemented     | `platform/governance`, applied manually                                                 |
| OIDC identities for CI, separate plan and apply identities       | Implemented     | `platform/identity/github-oidc`, applied manually                                       |
| PR plan for connectivity and management                          | Implemented     | `terraform-matrix-plan.yml`                                                             |
| Weekly drift detection for connectivity and management           | Implemented     | `drift-detection.yml`                                                                   |
| CI apply                                                         | Disabled        | All platform applies are manual by design                                               |
| Management group hierarchy as code                               | Not in this repo | The management groups exist in Azure and are read, not managed                         |
| Hub NVA, Azure Firewall, Bastion, VPN/ExpressRoute gateway       | Planned         | Cost trade-offs recorded in ADR-002                                                     |
| Provider lock files committed (ADR-004)                          | Planned         | Lock files are currently gitignored; providers use `~>` constraints                    |

---

## Repository Structure

```
azure-landing-zone/
├── .github/
│   ├── terraform-modules.json        ← module registry: which modules CI plans / applies
│   ├── scripts/
│   │   └── detect-modules.sh         ← maps changed files to registered modules
│   └── workflows/
│       ├── terraform-matrix-plan.yml     ← PR: fmt + validate every changed module, plan the plan-enabled ones
│       ├── terraform-matrix-apply.yml    ← merge: reports modules awaiting manual apply (CI apply disabled)
│       └── drift-detection.yml           ← weekly: drift detection on connectivity and management
│
├── docs/
│   ├── adr/                         ← Architecture Decision Records
│   │   ├── ADR-001.md               # per-module remote state
│   │   ├── ADR-002.md               # hub-spoke topology
│   │   ├── ADR-003.md               # OIDC workload identity
│   │   └── ADR-004.md               # provider pinning
│   └── architecture.md              ← diagrams and design documentation
│
└── platform/
    ├── bootstrap/                   ← tier 0: state storage, versioning, lock (local state)
    │
    ├── connectivity/                ← tier 1: ALL network topology
    │   ├── main.tf                  # hub VNet and subnets
    │   ├── spokes.tf                # workloads and data spoke VNets, rg-taskflow landing zone
    │   ├── peering.tf               # all VNet peerings
    │   ├── nsg.tf                   # NSGs and rules
    │   ├── udr.tf                   # route tables and associations
    │   ├── diagnostics.tf           # NSG diagnostic logs → law-platform
    │   ├── private-dns.tf           # Key Vault private DNS zone and workloads VNet link
    │   ├── variables.tf
    │   ├── outputs.tf               # IDs consumed by other modules and workloads
    │   ├── backend.tf
    │   └── providers.tf
    │
    ├── management/                  ← tier 1: observability, alerts, backup, budgets
    │   ├── main.tf                  # Log Analytics workspace
    │   ├── action-groups.tf         # central alert action group
    │   ├── activity-logs.tf         # subscription Activity Log → law-platform
    │   ├── alerts.tf                # KQL scheduled query alerts
    │   ├── backup.tf                # Recovery Services Vault and VM backup policy
    │   ├── budget.tf                # subscription and workload RG budget alerts
    │   ├── terraform.tfvars.example
    │   ├── outputs.tf
    │   ├── variables.tf
    │   ├── backend.tf
    │   └── providers.tf
    │
    ├── governance/                  ← tier 2: Azure Policy (manual apply)
    │   └── terraform.tfvars.example
    │
    └── identity/
        └── github-oidc/             ← tier 2: OIDC federation for all CI identities (manual apply)
```

---

## Architecture

### Management Group Hierarchy

Policy definitions and assignments are created at the management group named by `management_group_name` in `platform/governance`, and propagate to everything below it. The management groups themselves were created outside Terraform: this repository reads them through a data source and does not manage them. All platform and workload resources currently live in a single subscription.

```mermaid
graph TD
    TRG["Tenant Root Group"]
    MG["moshstaq<br/>management group"]
    PLAT["platform<br/><i>intended for shared infrastructure subscriptions</i>"]
    WORK["workloads<br/><i>application landing zones</i>"]
    SUB["Platform subscription<br/><i>all resources today</i>"]

    TRG --> MG
    MG --> PLAT
    MG --> WORK
    WORK --> SUB

    classDef mg fill:#0078D4,color:#fff,stroke:#005a9e
    classDef sub fill:#e6f3ff,stroke:#0078D4
    class MG,PLAT,WORK mg
    class SUB sub
```

### Hub-Spoke Network Topology

```mermaid
flowchart TB
    subgraph HUB["vnet-hub 10.0.0.0/16 · rg-platform-connectivity"]
        direction LR
        SHARED["snet-shared-services<br/>10.0.1.0/24"]
        APPGW["snet-appgw<br/>10.0.2.0/24"]
        NVASUB["snet-nva<br/>10.0.3.0/28<br/>no NSG by design"]
        NVA["NVA 10.0.3.4<br/><b>planned, not deployed</b>"]
        DNS["privatelink.vaultcore.azure.net<br/>private DNS zone"]
        NVASUB --- NVA
    end

    subgraph WL["vnet-workloads 10.1.0.0/16 · rg-workloads"]
        direction LR
        COMPUTE["snet-compute<br/>10.1.1.0/24"]
        CONT["snet-containers<br/>10.1.3.0/24<br/>Container Apps delegation<br/>nsg-containers"]
        AKS["snet-aks<br/>10.1.4.0/22<br/>nsg-aks"]
    end

    subgraph DATA["vnet-data 10.2.0.0/16 · rg-data"]
        DSVC["snet-data-services<br/>10.2.0.0/24"]
    end

    HUB <-->|"peering"| WL
    HUB <-->|"peering"| DATA
    DNS -.->|"VNet link"| WL
    WL -.->|"rt-workload: 10.2.0.0/16 → 10.0.3.4"| NVA
    DATA -.->|"rt-data: 10.1.0.0/16 → 10.0.3.4"| NVA

    classDef planned fill:#fff4ce,stroke:#c45000,stroke-dasharray: 5 5,color:#000
    class NVA planned
    style HUB fill:#e6f3ff,stroke:#0078D4
    style WL fill:#e6ffe6,stroke:#107c10
    style DATA fill:#fff8e6,stroke:#c45000
```

Solid lines are deployed; dashed lines are routes and links. The dashed amber box is planned and not deployed by this repository.

### Inter-Spoke Routing

Spoke-to-spoke traffic is not transitive through peering alone. Both spoke route tables send the other spoke's address range to `10.0.3.4` in `snet-nva`, so cross-spoke traffic would be inspected in the hub and return symmetrically. There is no default (`0.0.0.0/0`) route: internet egress is not forced through the hub.

**Current state:** no NVA, NIC or `platform/nva` module exists in this repository. Unless an appliance has been deployed at `10.0.3.4` outside Terraform, traffic between the workloads and data spokes has no working next hop. Spoke-to-hub traffic is unaffected. The design intends AKS internet egress to use a NAT Gateway rather than the NVA; no NAT Gateway is defined in this repository.

### Terraform State Strategy

Each module owns an isolated state file in Azure Blob Storage. Within this repository, `platform/connectivity` reads the Log Analytics workspace ID from `platform/management` state via `terraform_remote_state`. `platform/identity/github-oidc` looks up the resource groups and subnet it needs with `azurerm` data sources, and `platform/governance` takes the workspace ID as an input variable.

Cross-repository consumption is a different problem. A state file holds every attribute of every managed resource, including values marked `sensitive`, so a public workload repository granted read access to platform state exposes the whole platform inventory to get at three resource IDs. stratum-platform therefore consumes this platform through `azurerm` data sources only, which resolve the same values and fail at plan time if the resource is missing.

taskflow-platform predates that decision and reads `platform-connectivity.tfstate` and `platform-management.tfstate` directly. It is superseded rather than maintained, so the pattern is recorded here rather than reworked. The reasoning is in stratum-platform ADR-001.

```
tfstate/
├── platform-connectivity.tfstate
├── platform-management.tfstate
├── platform-governance.tfstate
└── platform-github-oidc.tfstate
```

`platform/bootstrap` keeps local state, because it creates the storage account the others use. State is protected by blob versioning, 7-day blob and container soft delete, and a `CanNotDelete` resource lock on `rg-tfstate`.

## Platform Modules

### bootstrap — Tier 0

Provisions the remote state storage account (TLS 1.2 minimum, no public blob access), container, versioning, soft delete, and the `CanNotDelete` resource lock on `rg-tfstate`. This module must be applied first and its state is local. All subsequent modules use the storage account it creates.

### connectivity — Tier 1

Owns all network topology: hub VNet, spoke VNets, subnets, NSGs, route tables, VNet peerings, the Key Vault private DNS zone, and NSG diagnostic settings. Also provisions workload landing zone resource groups — `rg-workloads`, `rg-data`, and `rg-taskflow` — as boundaries for workload repositories to deploy into.

`snet-containers` is delegated to Azure Container Apps environments (`Microsoft.App/environments`). NSGs are attached to `snet-containers` (default rules only) and `snet-aks` (allows all inbound from the hub range). The other subnets have no NSG. The NVA subnet has no NSG by design: traffic policy there would be enforced on the NVA itself.

Key files:

- `main.tf` — hub VNet, subnets including NVA subnet
- `spokes.tf` — spoke VNets, subnets, landing zone resource groups
- `peering.tf` — all VNet peerings
- `nsg.tf` — NSGs and rules
- `udr.tf` — route tables and subnet associations
- `diagnostics.tf` — NSG diagnostic logs to law-platform
- `private-dns.tf` — `privatelink.vaultcore.azure.net` zone, linked to `vnet-workloads`
- `outputs.tf` — IDs consumed by other modules and workloads

### management — Tier 1

Owns centralised observability and cost management: Log Analytics workspace, action group, subscription Activity Log diagnostic setting, KQL scheduled query alerts, Recovery Services Vault, VM backup policy, and subscription and workload resource group budgets.

Key files:

- `main.tf` — Log Analytics workspace
- `alerts.tf` — three KQL scheduled query alerts
- `action-groups.tf` — central alert action group
- `activity-logs.tf` — subscription activity log forwarding
- `backup.tf` — Recovery Services Vault and VM backup policy
- `budget.tf` — subscription and rg-taskflow budget alerts
- `outputs.tf` — workspace ID and action group ID

### governance — Tier 2 — Manual Only

Manages Azure Policy definitions and assignments at management group scope. Three custom policy definitions and four assignments are created; effects and scoping are documented under Platform Services below.

This module is excluded from CI plan, apply and drift detection. It operates at management group scope, which needs write access to policy definitions and assignments there (for example Resource Policy Contributor), beyond the least-privilege boundary for a CI identity. Changes require a manual, reviewed apply. Pull requests that change it still get `terraform fmt` and offline `validate`, and the PR comment marks the module as not planned. An earlier DeployIfNotExists assignment also needed User Access Administrator for its managed identity; that requirement went away when the policy became AuditIfNotExists (PR #26).

### identity/github-oidc — Tier 2 — Manual Only

Manages the GitHub Actions app registrations and service principals for workload repositories using `for_each` over a `repos` variable, plus a separate plan identity for this repository. The platform controls which repositories get Azure access and at what scope. Adding a new workload repository requires a new entry in `terraform.tfvars` and corresponding RBAC in `rbac.tf`.

This module is excluded from CI plan, apply and drift detection. It manages Entra ID application registrations, which requires Microsoft Graph permissions that are too broad for an automated pipeline. Changes require manual apply by an operator with sufficient Graph permissions. See `docs/adr/ADR-003.md`.

#### Current Service Principals

| Identity                                                   | Scope                       | Role                          |
| ---------------------------------------------------------- | --------------------------- | ----------------------------- |
| azure-landing-zone (apply)                                 | rg-platform-connectivity    | Contributor                   |
| azure-landing-zone (apply)                                 | rg-platform-management      | Contributor                   |
| azure-landing-zone (apply)                                 | rg-workloads                | Contributor                   |
| azure-landing-zone (apply)                                 | rg-data                     | Contributor                   |
| azure-landing-zone (apply)                                 | rg-tfstate                  | Storage Blob Data Contributor |
| azure-landing-zone (apply)                                 | rg-tfstate                  | Reader                        |
| azure-landing-zone (apply)                                 | rg-taskflow                 | Reader                        |
| azure-landing-zone (apply)                                 | subscription                | Monitoring Reader             |
| azure-landing-zone (apply)                                 | subscription                | Cost Management Reader        |
| azure-landing-zone (apply)                                 | management group            | Reader                        |
| azure-landing-zone (plan, `sp-github-actions-azure-landing-zone-plan`) | rg-tfstate      | Storage Blob Data Contributor |
| azure-landing-zone (plan)                                  | management group            | Reader                        |
| taskflow-platform                                          | rg-taskflow                 | Contributor                   |
| taskflow-platform                                          | rg-workloads                | Network Contributor           |
| taskflow-platform                                          | rg-tfstate                  | Storage Blob Data Contributor |
| taskflow-platform                                          | rg-tfstate                  | Reader                        |
| stratum-platform                                           | rg-workloads                | Contributor                   |
| stratum-platform                                           | rg-platform-connectivity    | Reader                        |
| stratum-platform                                           | rg-platform-management      | Reader                        |
| stratum-platform                                           | rg-taskflow                 | Reader                        |
| stratum-platform                                           | rg-tfstate                  | Storage Blob Data Contributor |
| stratum-platform                                           | rg-tfstate                  | Reader                        |

The plan identity needs blob write on `rg-tfstate` to take the state lease (lock) during `terraform plan`. It has no write access to any platform resource.

#### Federated Credentials

| Identity                     | Subjects trusted                                                  |
| ---------------------------- | ----------------------------------------------------------------- |
| azure-landing-zone (apply)   | `environment:azure-production` only                               |
| azure-landing-zone (plan)    | `ref:refs/heads/main`, `pull_request`                             |
| taskflow-platform            | `ref:refs/heads/main`, `pull_request`, `environment:azure-production` |
| stratum-platform             | `ref:refs/heads/main`, `pull_request`, `environment:azure-production` |

Only a job running in the `azure-production` GitHub environment can obtain a token for the landing-zone apply identity. PR and scheduled jobs in this repository use the plan identity.

---

## Platform Services

### Governance (Azure Policy)

Four assignments at management group scope, inherited by all child subscriptions:

| Assignment                                   | Definition                    | Effect           | Purpose                                                          |
| -------------------------------------------- | ----------------------------- | ---------------- | ---------------------------------------------------------------- |
| Require Environment tag on resource groups   | Custom                        | Audit            | Flags resource groups without an `Environment` tag               |
| Allow eastus2 only                           | Custom (Indexed mode)         | Deny             | Blocks resources outside the allowed regions                     |
| Allowed locations for resource groups        | Built-in                      | Audit            | Covers resource groups, which Indexed mode does not evaluate (issue #27) |
| Audit Activity Log diagnostics               | Custom                        | AuditIfNotExists | Reports subscriptions whose Activity Log is not sent to law-platform |

The Activity Log policy only audits. Terraform (`platform/management/activity-logs.tf`) is the single owner of the diagnostic setting; an earlier DeployIfNotExists version conflicted with it (issue #28). The resource group locations assignment is in Audit while existing groups are reviewed; switching it to Deny is a planned follow-up.

### Observability

Centralised Log Analytics workspace (`law-platform`, 30-day retention, 1 GB daily cap) receives:

- NSG diagnostic logs (`NetworkSecurityGroupEvent`, `NetworkSecurityGroupRuleCounter`) from `nsg-containers` and `nsg-aks`. These are NSG event and rule-counter logs, not NSG or VNet flow logs.
- The subscription's Activity Log (8 categories) via a subscription diagnostic setting.

Three KQL-based scheduled query alerts run against this workspace:

| Alert                            | Severity | Frequency | Query matches                                                 |
| -------------------------------- | -------- | --------- | ------------------------------------------------------------- |
| alert-policy-noncompliance       | 2 (Warning) | Hourly | Failed Activity Log entries in the Policy category            |
| alert-terraform-apply-failure    | 1 (Error)   | Hourly | Failed Activity Log operations whose name contains `deployments` (ARM deployments) |
| alert-nsg-deny-spike             | 2 (Warning) | 15 min | More than 100 blocked connections in 15 minutes               |

All alerts route to a central Action Group (`ag-platform-alerts`) with email notification.

### Backup & Disaster Recovery

A Recovery Services Vault (`rsv-platform`, locally redundant, soft delete and immutability disabled) in `rg-platform-management` provides the backup infrastructure. A daily VM backup policy (`bkpol-vm-daily`: 7 daily, 4 weekly, 3 monthly restore points) is provisioned; no VMs are currently registered to it. Infrastructure defined in Terraform is recovered by re-applying it. The vault exists for workload data that Terraform cannot recover.

### Authentication

All workflows authenticate via OIDC. The `ARM_USE_OIDC: true` and `ARM_USE_AZUREAD: true` environment variables are set at workflow level. GitHub stores no Azure credentials: the repository secrets hold the client IDs, tenant ID and subscription ID, none of which are credentials, plus `ALERT_EMAIL` (see Variable inputs).

## CI/CD Pipeline

All workflows authenticate via OIDC. The backend uses blob lease locking to prevent concurrent operations on the same state. No workflow applies platform changes.

### How It Works

```mermaid
flowchart TD
    PR["Pull request touching platform/** or the pipeline"]
    DETECT["Detect changed modules<br/>.github/terraform-modules.json<br/><i>pipeline change selects every module</i>"]
    CHECK["Every changed module:<br/>fmt -check, init -backend=false, validate<br/><i>no Azure access</i>"]
    Q{"plan_enabled?"}
    PLAN["terraform plan with the plan identity<br/>connectivity, management<br/><i>IDs and emails redacted</i>"]
    NP["NOT PLANNED: manual plan required<br/>governance, github-oidc<br/><i>warning annotation</i>"]
    COMMENT["One PR comment, updated in place<br/>a plan error fails the check"]
    MERGE["Peer review, merge to main"]
    APPLY["Platform Apply workflow:<br/>'Manual apply required' warnings<br/><i>apply_enabled is false for every module</i>"]
    OP["Operator runs a reviewed plan and apply locally"]
    DRIFT["Weekly drift detection<br/>Mondays 06:00 UTC<br/>connectivity, management"]
    DIFF{"Non-empty plan?"}
    ISSUE["GitHub issue opened or updated"]
    OK["No drift"]

    PR --> DETECT --> CHECK --> Q
    Q -->|yes| PLAN --> COMMENT
    Q -->|no| NP --> COMMENT
    COMMENT --> MERGE --> APPLY --> OP
    DRIFT --> DIFF
    DIFF -->|yes| ISSUE
    DIFF -->|no| OK

    classDef warn fill:#fff4ce,stroke:#c45000,color:#000
    classDef bad fill:#d13438,color:#fff
    classDef good fill:#107c10,color:#fff
    class NP,APPLY warn
    class ISSUE bad
    class OK,MERGE good
```

### Module Registry

`.github/terraform-modules.json` sets, per module:

| Module               | plan_enabled | apply_enabled | Drift detection | Why                                                               |
| -------------------- | ------------ | ------------- | --------------- | ----------------------------------------------------------------- |
| connectivity         | true         | false         | Yes             | Plan identity can read it; applies are manual                     |
| management           | true         | false         | Yes             | Plan identity can read it; applies are manual                     |
| governance           | false        | false         | No              | Management group scope privileges exceed the CI boundary          |
| identity/github-oidc | false        | false         | No              | Requires Microsoft Graph permissions incompatible with CI         |

### Variable inputs

Environment-specific values are not committed. `terraform.tfvars` files are gitignored, except the non-sensitive `platform/identity/github-oidc/terraform.tfvars`; each module that needs inputs has a `terraform.tfvars.example`.

| Module               | Variable                     | Local apply                              | CI                                   |
| -------------------- | ---------------------------- | ---------------------------------------- | ------------------------------------ |
| management           | `alert_email`                | `terraform.tfvars` or `TF_VAR_alert_email` | `ALERT_EMAIL` repository secret     |
| governance           | `management_group_name`, `log_analytics_workspace_id` | `terraform.tfvars` or `TF_VAR_*` | Not run in CI                      |
| identity/github-oidc | `management_group_id`        | `TF_VAR_management_group_id` or a gitignored `*.auto.tfvars` | Not run in CI   |

The plan and drift workflows fail early with a clear error if `ALERT_EMAIL` is not set, rather than reporting a false change.

## Cost Management

This project runs on a small monthly budget. Workloads are deployed for learning, validated, then destroyed.

| Resource                  | Status                           | Monthly Cost  |
| ------------------------- | -------------------------------- | ------------- |
| Storage Account (tfstate) | Permanent                        | £1            |
| Log Analytics Workspace   | Permanent                        | £1            |
| Recovery Services Vault   | No cost until a VM is registered | £0            |
| **Total**                 |                                  | **~£2/month** |

Budgets are set in the subscription's billing currency: 20 per month on the subscription (alerts at 50%, 80% and 100% actual, and 110% forecast) and 15 per month on `rg-taskflow` (80% and 100% actual, 120% forecast). The forecast thresholds warn before a limit is reached, which matters most for ephemeral workloads like AKS.

---

## Deployment Order

Modules must be deployed in dependency order:

```bash
# 1. Bootstrap — remote state storage (local state)
cd platform/bootstrap && terraform init && terraform apply

# 2. Management — connectivity reads its workspace ID from state
cd platform/management && terraform init && terraform apply

# 3. Connectivity — creates the resource groups and subnets identity looks up
cd platform/connectivity && terraform init && terraform apply

# 4. Identity — OIDC identities and RBAC (manual only)
cd platform/identity/github-oidc && terraform init && terraform apply

# 5. Governance — needs the law-platform workspace ID (manual only)
cd platform/governance && terraform init && terraform apply
```

After step 4, PRs that change connectivity or management get a plan in CI. All applies, including connectivity and management, are run manually after reviewing a plan. See Variable inputs for the values each module needs.

---

## Resource Group Layout

| Resource Group           | Tier         | Purpose                                         | Lifecycle                               |
| ------------------------ | ------------ | ----------------------------------------------- | --------------------------------------- |
| rg-tfstate               | Platform     | Terraform remote state storage                  | Permanent                               |
| rg-platform-connectivity | Platform     | Hub VNet, Key Vault private DNS zone            | Permanent                               |
| rg-platform-management   | Platform     | Log Analytics, alerts, backup, budgets          | Permanent                               |
| rg-workloads             | Landing Zone | Workloads spoke VNet, NSGs, route table         | Permanent                               |
| rg-data                  | Landing Zone | Data spoke VNet, `snet-data-services`, route table | Permanent                            |
| rg-taskflow              | Landing Zone | Empty boundary for taskflow-platform            | Permanent boundary / Ephemeral contents |

---

## Architecture Decision Records

| ADR     | Decision                                                 | Implementation                                  |
| ------- | -------------------------------------------------------- | ----------------------------------------------- |
| ADR-001 | Per-module Azure Blob Storage for Terraform remote state | Implemented                                     |
| ADR-002 | Hub-spoke network topology                               | Implemented, except the NVA (planned)           |
| ADR-003 | OIDC workload identity over service principal secrets    | Implemented                                     |
| ADR-004 | Terraform provider pinning to exact versions             | Not yet implemented (see the ADR's status note) |

Full records in `docs/adr/`.

---

## Related Repositories

| Repository                                                         | Relationship                            |
| ------------------------------------------------------------------ | --------------------------------------- |
| [stratum-platform](https://github.com/moshstaq/stratum-platform)   | Multi-cloud platform consumer           |
| [aws-landing-zone](https://github.com/moshstaq/aws-landing-zone)   | Sibling foundation on AWS               |
| [taskflow-platform](https://github.com/moshstaq/taskflow-platform) | Workload onboarded on the azure-landing |

---

## Author

github.com/moshstaq
