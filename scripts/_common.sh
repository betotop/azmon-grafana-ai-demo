#!/usr/bin/env bash
# Shared helpers. Source this file; do not run it.

# Audience of the Azure Managed Grafana API (first-party application ID).
GRAFANA_RESOURCE="ce34e7e5-485f-4d76-964f-b3d2b16d1e4f"
# API version of the "default Azure Monitor workspace of a subscription" setting.
MONITOR_SETTINGS_API="2025-06-03-preview"

info() { printf '\033[36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33mWARN:\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# azd hooks already receive the environment values. When a script is run by hand,
# load them from the selected azd environment.
load_azd_env() {
  if [ -z "${AZURE_RESOURCE_GROUP:-}" ] && command -v azd >/dev/null 2>&1; then
    set -a
    eval "$(azd env get-values 2>/dev/null)"
    set +a
  fi
}

require() {
  for name in "$@"; do
    eval "value=\${$name:-}"
    [ -n "$value" ] || fail "$name is not set. Run this from the repo root after 'azd provision'."
  done
}

monitor_settings_url() {
  echo "https://management.azure.com/subscriptions/${AZURE_SUBSCRIPTION_ID}/providers/Microsoft.Monitor/settings/default?api-version=${MONITOR_SETTINGS_API}"
}
