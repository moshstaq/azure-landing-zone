# Non-sensitive configuration, committed on purpose (see .gitignore).
# management_group_id is not stored here: supply it with TF_VAR_management_group_id
# or a gitignored *.auto.tfvars file. This module is applied manually.

github_org  = "moshstaq"
environment = "platform"

repos = {
  "azure-landing-zone" = {
    display_name = "sp-github-actions-azure-landing-zone"
  }
  "taskflow-platform" = {
    display_name = "sp-taskflow-platform"
  }
  "stratum-platform" = {
    display_name = "sp-github-actions-stratum-platform"
  }
}
