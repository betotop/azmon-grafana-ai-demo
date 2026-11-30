#!/usr/bin/env bash
# Prints the URLs you need during the demo.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require AZURE_SUBSCRIPTION_ID AZURE_RESOURCE_GROUP

PORTAL="https://portal.azure.com/#@${AZURE_TENANT_ID:-}/resource"
RG_ID="/subscriptions/${AZURE_SUBSCRIPTION_ID}/resourceGroups/${AZURE_RESOURCE_GROUP}"

cat <<EOF

  Azure Monitor + Grafana + AI demo
  ---------------------------------------------------------------------------
  API                 ${API_URL:-n/a}
  API docs            ${API_URL:-n/a}/docs
  Grafana             ${GRAFANA_ENDPOINT:-n/a}
  Grafana dashboards  ${GRAFANA_ENDPOINT:-n/a}/dashboards/f/azmon-ai-demo
  Grafana MCP server  ${GRAFANA_ENDPOINT:-n/a}/api/azure-mcp
  Application Insights ${PORTAL}${APPINSIGHTS_ID:-}/overview
  Alerts              ${PORTAL}${RG_ID}/alerts
  Resource group      ${PORTAL}${RG_ID}/overview
  ---------------------------------------------------------------------------
  Next:  ./scripts/traffic.sh 10        generate traffic for 10 minutes
         ./scripts/chaos.sh latency     inject a fault (latency | errors | dependency | off)
         docs/GUION-DEMO.md             the 20-minute demo script

EOF

if [ "${ARC_ENABLED:-false}" = "true" ]; then
  first_server=$(printf '%s' "${ARC_LINUX_SERVERS:-} ${ARC_WINDOWS_SERVERS:-}" | awk '{print $1}')
  cat <<EOF
  Azure Arc (simulated on-premises servers)
  ---------------------------------------------------------------------------
  Servers             ${ARC_LINUX_SERVERS:-} ${ARC_WINDOWS_SERVERS:-}
  One server          ${PORTAL}${RG_ID}/providers/Microsoft.HybridCompute/machines/${first_server}/overview
  Policy compliance   ${PORTAL}${RG_ID}/policies
  Grafana dashboard   ${GRAFANA_ENDPOINT:-n/a}/d/azmon-hybrid
  ---------------------------------------------------------------------------
  Next:  ./scripts/arc-chaos.sh status          connection status of every server
         ./scripts/arc-chaos.sh cpu <server>    saturate the CPU of a server
         ./scripts/arc-patch.sh status          pending updates per server

EOF
fi
