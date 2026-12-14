# GitHub Actions OIDC Authentication for Azure

This module configures secretless CI/CD authentication from GitHub Actions to Azure using OpenID Connect (OIDC) federated credentials. It is applied manually: it manages Entra ID app registrations, which needs Microsoft Graph permissions that the CI identities do not have.

## Overview

GitHub issues a short-lived token to each workflow run. Entra ID exchanges it for an Azure access token when the token's subject matches a federated credential on an app registration. No client secrets or certificates are created.

## What it creates

| Resource | Count | Notes |
| --- | --- | --- |
| App registration + service principal per repository | 3 | `for_each` over `var.repos`: azure-landing-zone, taskflow-platform, stratum-platform |
| Plan identity for this repository | 1 | `sp-github-actions-azure-landing-zone-plan`, used by PR plans and drift detection |
| Federated identity credentials | 9 | See below |
| Role assignments | 22 | See `rbac.tf` and the table in the repository README |

## Federated credentials

| Identity | Credential | Subject |
| --- | --- | --- |
| azure-landing-zone (apply) | `github-environment-production` | `repo:<org>/azure-landing-zone:environment:azure-production` |
| azure-landing-zone (plan) | `github-main-branch` | `repo:<org>/azure-landing-zone:ref:refs/heads/main` |
| azure-landing-zone (plan) | `github-pull-requests` | `repo:<org>/azure-landing-zone:pull_request` |
| taskflow-platform, stratum-platform | `github-main-branch` | `repo:<org>/<repo>:ref:refs/heads/main` |
| taskflow-platform, stratum-platform | `github-pull-requests` | `repo:<org>/<repo>:pull_request` |
| taskflow-platform, stratum-platform | `github-environment-production` | `repo:<org>/<repo>:environment:azure-production` |

The apply identity for this repository trusts only the `azure-production` environment, so PR and scheduled jobs can only obtain the plan identity.

## RBAC summary

| Identity | Scope | Role |
| --- | --- | --- |
| azure-landing-zone (apply) | rg-platform-connectivity, rg-platform-management, rg-workloads, rg-data | Contributor |
| azure-landing-zone (apply) | rg-tfstate | Storage Blob Data Contributor, Reader |
| azure-landing-zone (apply) | rg-taskflow | Reader |
| azure-landing-zone (apply) | subscription | Monitoring Reader, Cost Management Reader |
| azure-landing-zone (apply) | management group | Reader |
| azure-landing-zone (plan) | rg-tfstate | Storage Blob Data Contributor (state lease during plan) |
| azure-landing-zone (plan) | management group | Reader |
| taskflow-platform | rg-taskflow | Contributor |
| taskflow-platform | rg-workloads | Network Contributor |
| taskflow-platform | rg-tfstate | Storage Blob Data Contributor, Reader |
| stratum-platform | rg-workloads | Contributor |
| stratum-platform | rg-platform-connectivity, rg-platform-management, rg-taskflow | Reader |
| stratum-platform | rg-tfstate | Storage Blob Data Contributor, Reader |

## Components

| File | Purpose |
| --- | --- |
| `main.tf` | Data sources, app registrations, service principals, federated credentials |
| `rbac.tf` | Role assignments, and the `azure-production` environment credentials |
| `variables.tf` | Input variables |
| `terraform.tfvars` | Non-sensitive configuration: GitHub org and the `repos` map |
| `outputs.tf` | Client IDs and object IDs needed for GitHub secrets |
| `providers.tf` | AzureRM and AzureAD provider configuration |
| `backend.tf` | Remote state configuration (Entra ID auth to the state account) |

## Inputs

`management_group_id` is not committed. Supply it before planning:

```bash
export TF_VAR_management_group_id="<management-group-id>"
```

The resource groups looked up in `main.tf` must exist first, so apply `platform/management` and `platform/connectivity` before this module.

## GitHub secrets

After applying, set these repository secrets on azure-landing-zone:

| Secret | Source |
| --- | --- |
| `AZURE_CLIENT_ID` | `terraform output -raw landing_zone_client_id` |
| `AZURE_PLAN_CLIENT_ID` | `terraform output -raw landing_zone_plan_client_id` |
| `AZURE_TENANT_ID` | Your tenant ID |
| `AZURE_SUBSCRIPTION_ID` | The platform subscription ID |

Workload repositories use `taskflow_client_id` and `stratum_platform_client_id`. None of these values are credentials.

## Usage

```bash
terraform init
terraform plan    # review carefully: deleting a credential or role assignment breaks CI
terraform apply
terraform output
```

## Troubleshooting

| Error | Likely cause | Fix |
| --- | --- | --- |
| `AuthorizationPermissionMismatch` on the backend | `ARM_USE_AZUREAD` not set | Set `ARM_USE_AZUREAD: true` in the workflow |
| `No matching federated identity record found` | Subject mismatch | Check the repository name, branch or environment against the table above |
| `does not have authorization to perform action` | Missing role assignment | Add the assignment in `rbac.tf` |

## Design decisions

- **OIDC over secrets:** no credential to rotate or leak. See `docs/adr/ADR-003.md`.
- **Separate plan and apply identities:** PR and scheduled jobs cannot obtain write access to platform resources.
- **Resource group scope:** workload identities get roles on the resource groups they deploy into, not on the subscription.
- **Out-of-band credentials:** any federated credential not declared here is a risk, because plan and drift detection cannot see it (issue #29).
