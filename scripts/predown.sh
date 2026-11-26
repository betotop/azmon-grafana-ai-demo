#!/usr/bin/env bash
# predown hook: if the subscription points to this demo's Azure Monitor workspace,
# remove the association so it does not dangle after the workspace is deleted.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env

[ -n "${AZURE_SUBSCRIPTION_ID:-}" ] && [ -n "${AZURE_MONITOR_WORKSPACE_ID:-}" ] || exit 0

current=$(az rest --method get --url "$(monitor_settings_url)" \
  --query properties.defaultAzureMonitorWorkspace -o tsv 2>/dev/null || true)
current_lc=$(printf '%s' "$current" | tr '[:upper:]' '[:lower:]')
target_lc=$(printf '%s' "$AZURE_MONITOR_WORKSPACE_ID" | tr '[:upper:]' '[:lower:]')

if [ -n "$current" ] && [ "$current_lc" = "$target_lc" ]; then
  info "Removing the subscription association with the demo Azure Monitor workspace"
  az rest --method delete --url "$(monitor_settings_url)" >/dev/null 2>&1 \
    || warn "Could not remove the association; remove it from Azure Monitor > Issues settings if needed."
fi
exit 0
