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

# --- Azure Arc-enabled servers -------------------------------------------------
ARC_API="2026-09-01"

arc_machine_url() { # arc_machine_url <server>
  echo "https://management.azure.com/subscriptions/${AZURE_SUBSCRIPTION_ID}/resourceGroups/${AZURE_RESOURCE_GROUP}/providers/Microsoft.HybridCompute/machines/$1"
}

arc_status() { # arc_status <server>  -> Connected | Disconnected | (empty when it does not exist)
  az rest --method get --url "$(arc_machine_url "$1")?api-version=${ARC_API}" --query properties.status -o tsv 2>/dev/null || true
}

arc_os() { # arc_os <server>  -> linux | windows | (empty when it is not a server of the demo)
  case " ${ARC_LINUX_SERVERS:-} " in *" $1 "*) echo linux; return ;; esac
  case " ${ARC_WINDOWS_SERVERS:-} " in *" $1 "*) echo windows; return ;; esac
  echo ""
}

require_arc() {
  [ "${ARC_ENABLED:-false}" = "true" ] || fail "Azure Arc is not enabled in this environment. Run: azd env set ENABLE_ARC true && azd provision"
  require AZURE_SUBSCRIPTION_ID AZURE_RESOURCE_GROUP AZURE_LOCATION ARC_ONPREM_RESOURCE_GROUP
}
