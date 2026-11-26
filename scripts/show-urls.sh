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
