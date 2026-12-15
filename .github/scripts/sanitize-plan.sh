#!/usr/bin/env bash
# Redacts identifiers from Terraform output before it is printed to a public
# log, uploaded as an artifact, or posted to a PR comment or issue.
#   - any GUID (subscription, tenant, client, object and principal IDs) -> ***
#   - any email address -> <redacted-email>
# Usage: sanitize-plan.sh <file>   (edits the file in place)
set -euo pipefail
sed -E -i \
  -e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/***/g' \
  -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<redacted-email>/g' \
  "$1"
