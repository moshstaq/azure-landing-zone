#!/usr/bin/env bash
# Lists the registered platform modules touched between two commits.
#
# Usage: detect-modules.sh <base-sha> <head-sha>
# Prints a JSON array of registry entries, sorted by tier.
# If the registry or a workflow changed, every module is returned, so that
# changes to the pipeline itself are exercised against all modules.
set -euo pipefail

BASE="$1"
HEAD="$2"
REGISTRY=".github/terraform-modules.json"

CHANGED=$(git diff --name-only "$BASE" "$HEAD")
echo "Changed files:" >&2
echo "$CHANGED" | sed 's/^/  /' >&2

if echo "$CHANGED" | grep -qE '^(\.github/terraform-modules\.json|\.github/workflows/|\.github/scripts/)'; then
  echo "Pipeline definition changed: selecting all registered modules." >&2
  jq -c '.modules | sort_by(.tier)' "$REGISTRY"
  exit 0
fi

jq -c --arg changed "$CHANGED" '
  ($changed | split("\n") | map(select(length > 0))) as $files
  | .modules
  | map(. as $m | select(any($files[]; startswith($m.path + "/"))))
  | sort_by(.tier)
' "$REGISTRY"
