#!/usr/bin/env bash
# postprovision hook:
#   1. Associates the subscription with the Azure Monitor workspace (required by Azure Monitor
#      issues and Azure Copilot Observability Agent investigations).
#   2. With ENABLE_ARC, connects the simulated on-premises servers to Azure Arc.
#   3. Imports the Grafana dashboards.
#   4. Writes the VS Code MCP configuration for the Grafana MCP server.
#   5. Prints the URLs of the demo.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require AZURE_SUBSCRIPTION_ID AZURE_RESOURCE_GROUP AZURE_MONITOR_WORKSPACE_ID GRAFANA_ENDPOINT

# --- 1. Subscription <-> Azure Monitor workspace -------------------------------
if [ "${ASSOCIATE_MONITOR_WORKSPACE:-true}" = "true" ]; then
  current=$(az rest --method get --url "$(monitor_settings_url)" \
    --query properties.defaultAzureMonitorWorkspace -o tsv 2>/dev/null || true)
  current_lc=$(printf '%s' "$current" | tr '[:upper:]' '[:lower:]')
  target_lc=$(printf '%s' "$AZURE_MONITOR_WORKSPACE_ID" | tr '[:upper:]' '[:lower:]')
  if [ -z "$current" ]; then
    info "Associating the subscription with the Azure Monitor workspace (for issues and investigations)"
    if az rest --method put --url "$(monitor_settings_url)" \
        --body "{\"properties\":{\"defaultAzureMonitorWorkspace\":\"$AZURE_MONITOR_WORKSPACE_ID\"}}" >/dev/null 2>&1; then
      info "Subscription associated"
    else
      warn "Could not associate the subscription (needs Contributor on the subscription). The portal offers to do it the first time you select Investigate on an alert. See docs/GUION-DEMO.md."
    fi
  elif [ "$current_lc" = "$target_lc" ]; then
    info "Subscription already associated with this Azure Monitor workspace"
  else
    warn "The subscription is already associated with another Azure Monitor workspace, left untouched:"
    warn "  $current"
    warn "Issues of this demo will be stored there."
  fi
fi

# --- 2. Azure Arc-enabled servers (only with ENABLE_ARC) --------------------------
if [ "${ARC_ENABLED:-false}" = "true" ]; then
  ./scripts/arc-onboard.sh || warn "The Azure Arc servers are not fully configured. Retry with ./scripts/arc-onboard.sh"
fi

# --- 3. Grafana dashboards ------------------------------------------------------
./scripts/import-dashboards.sh || warn "Dashboards were not imported. Retry later with ./scripts/import-dashboards.sh"

# --- 4. MCP configuration for VS Code -------------------------------------------
mkdir -p .vscode
cat > .vscode/mcp.json <<EOF
{
  "servers": {
    "azmon-grafana": {
      "type": "http",
      "url": "${GRAFANA_ENDPOINT}/api/azure-mcp"
    }
  }
}
EOF
info "Wrote .vscode/mcp.json (Grafana MCP server, Microsoft Entra sign-in)"

# --- 5. URLs --------------------------------------------------------------------
./scripts/show-urls.sh
