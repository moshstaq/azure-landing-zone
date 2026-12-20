# Architecture

This document covers the design of each layer of the landing zone — management hierarchy, networking, identity, CI/CD, and observability. Diagrams reflect the Terraform in this repository. Components that are designed but not built are labelled planned.

The diagrams are PNG exports of the draw.io files in [`docs/diagrams/`](diagrams/). To change one, open the `.drawio` file in draw.io (desktop or app.diagrams.net), edit it, and export it to PNG with the same name. Each PNG also embeds its diagram, so draw.io can open the PNG directly.

---

## Management Group Hierarchy

Policy assignments at the management group configured in `platform/governance` propagate down to all child management groups and subscriptions automatically. The management groups were created outside Terraform; this repository reads them and does not manage them.

![Management group hierarchy with the four policy assignments](diagrams/management-groups-and-policy.png)

The Activity Log assignment only audits: Terraform in `platform/management` owns the diagnostic setting (see issue #28).

---

## Hub-Spoke Network Topology

The landing zone owns the whole network: the hub VNet and both spoke VNets, with their subnets, NSGs and route tables, are defined in `platform/connectivity`. Workload repositories consume these as outputs and deploy into the spoke they need, without changing platform networking. Peering is bi-directional — spoke traffic can reach hub shared services, hub can reach spoke workloads. Cross-spoke routing is optional and off by default (`nva_enabled = false`, ADR-005): the spoke route tables hold no routes, so there is no spoke-to-spoke path and each spoke is self-contained. When `nva_enabled = true`, both spoke route tables send the other spoke's range to `10.0.3.4` in `snet-nva`. No NVA is deployed by this repository; it is deferred on cost, and Azure Firewall would be the production choice.

![Hub-spoke network topology with the optional NVA routes](diagrams/hub-spoke-network.png)

---

## Terraform State Architecture

Each module owns an isolated state file. Only one cross-module reference uses `terraform_remote_state`; the other dependencies are `azurerm` data sources or input variables. Arrows show the direction of the dependency (the module at the tail reads from the module at the head).

![Terraform state layout and module dependencies](diagrams/terraform-state.png)

> `platform/connectivity` reads `log_analytics_workspace_id` from `platform/management` state to configure NSG diagnostic settings. `platform/identity/github-oidc` looks up the resource groups (and `snet-aks`) with data sources, so they must exist first. `platform/governance` takes the workspace ID as a variable. Apply order: bootstrap, management, connectivity, identity, governance. `platform/bootstrap` uses local state.

---

## Identity & OIDC Authentication

No secrets stored in GitHub. The runner exchanges a short-lived JWT for an Azure access token scoped to specific resources.

![GitHub Actions to Azure OIDC token exchange](diagrams/github-oidc-flow.png)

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

![CI/CD pipeline: PR plan, manual apply and weekly drift detection](diagrams/cicd-pipeline.png)

---

## Observability Architecture

![Observability: log sources, Log Analytics workspace, alerts and action group](diagrams/observability.png)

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

Each spoke is an isolated network for a class of workload, defined by the platform so that workloads never touch platform networking. Workload repositories deploy into the spoke they need and consume its subnets and NSGs as outputs. Adding a second landing zone is a new spoke, not a change to existing infrastructure. The hub provides a single point for shared services and, when an NVA is deployed and `nva_enabled` is set, inspected inter-spoke routing.

### Why modular state over a single backend?

A monolithic state file means any Terraform operation locks the entire infrastructure. Separate state per module means platform changes don't block workload deployments and vice versa. It also limits the blast radius of a corrupted state file to one module.

### Why OIDC over service principal secrets?

Secrets rotate, get leaked, and require management overhead. OIDC federated credentials are bound to specific GitHub subjects (branch, PR) and issued as short-lived tokens. There is no credential to leak because no credential is stored.

### Why parallel plan, and sequential apply if CI apply is enabled?

Plan operations are read-only against the Azure API and idempotent — parallelising them is safe and speeds up PR feedback. Apply operations have ordering dependencies (management must exist before connectivity can read its state outputs), so the apply workflow is written to run one module at a time in tier order. CI apply is currently disabled for every module.

### Why do all platform modules have apply_enabled: false?

Platform infrastructure is sensitive. Auto-applying connectivity, governance, or identity changes could have wide blast radius — a misconfigured NSG affects all spokes, an identity mistake could lock the pipeline out of itself. Manual apply forces human review of every platform change. Speed is not the priority here. Plans still run in CI for connectivity and management, so reviewers see the proposed change on the PR.
