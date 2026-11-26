#!/usr/bin/env bash
# Imports grafana/dashboards/*.json into Azure Managed Grafana.
# Needs only the Azure CLI: `az rest` gets the Microsoft Entra token for the Grafana API.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require AZURE_SUBSCRIPTION_ID AZURE_RESOURCE_GROUP GRAFANA_ENDPOINT LOG_ANALYTICS_WORKSPACE_ID APPINSIGHTS_ID

FOLDER_UID="azmon-ai-demo"
FOLDER_TITLE="Azure Monitor AI Demo"

grafana() { # grafana <method> <path> [az rest args...]
  method=$1; path=$2; shift 2
  az rest --subscription "$AZURE_SUBSCRIPTION_ID" --method "$method" --url "${GRAFANA_ENDPOINT}${path}" --resource "$GRAFANA_RESOURCE" \
    --headers "Content-Type=application/json" "$@"
}

# The Grafana Admin role assigned by Bicep takes a few minutes to propagate.
info "Waiting for access to the Grafana API at $GRAFANA_ENDPOINT"
attempt=0
until grafana get /api/datasources --query "length(@)" -o tsv >/dev/null 2>&1; do
  attempt=$((attempt + 1))
  [ "$attempt" -ge 40 ] && fail "No access to the Grafana API after 10 minutes. Check that you have the Grafana Admin role on the workspace."
  sleep 15
done

AZMON_DS_UID=$(grafana get /api/datasources --query "[?type=='grafana-azure-monitor-datasource'].uid | [0]" -o tsv)
PROM_DS_UID=$(grafana get /api/datasources --query "[?type=='prometheus'].uid | [0]" -o tsv)
[ -n "$AZMON_DS_UID" ] || fail "The Azure Monitor data source was not found in Grafana."
[ -n "$PROM_DS_UID" ] || warn "No Prometheus data source yet (the Azure Monitor workspace integration can take a few minutes). PromQL panels will be empty until you re-run this script."
info "Data sources: Azure Monitor=$AZMON_DS_UID Prometheus=${PROM_DS_UID:-none}"

grafana post /api/folders --body "{\"uid\":\"$FOLDER_UID\",\"title\":\"$FOLDER_TITLE\"}" >/dev/null 2>&1 || true

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

for file in grafana/dashboards/*.json; do
  name=$(basename "$file")
  sed \
    -e "s|__AZMON_DS_UID__|${AZMON_DS_UID}|g" \
    -e "s|__PROM_DS_UID__|${PROM_DS_UID:-prometheus}|g" \
    -e "s|__SUBSCRIPTION_ID__|${AZURE_SUBSCRIPTION_ID}|g" \
    -e "s|__RESOURCE_GROUP__|${AZURE_RESOURCE_GROUP}|g" \
    -e "s|__LAW_ID__|${LOG_ANALYTICS_WORKSPACE_ID}|g" \
    -e "s|__APPI_ID__|${APPINSIGHTS_ID}|g" \
    -e "s|__APPI_NAME__|${APPINSIGHTS_NAME:-}|g" \
    -e "s|__API_ID__|${API_RESOURCE_ID:-}|g" \
    -e "s|__API_NAME__|${API_NAME:-}|g" \
    -e "s|__SQL_DB_ID__|${SQL_DATABASE_ID:-}|g" \
    -e "s|__SQL_SERVER__|${SQL_SERVER_NAME:-}|g" \
    -e "s|__SQL_DB__|${SQL_DATABASE_NAME:-}|g" \
    -e "s|__STORAGE_ID__|${STORAGE_ACCOUNT_ID:-}|g" \
    -e "s|__STORAGE_NAME__|${STORAGE_ACCOUNT_NAME:-}|g" \
    -e "s|__KV_ID__|${KEY_VAULT_ID:-}|g" \
    -e "s|__KV_NAME__|${KEY_VAULT_NAME:-}|g" \
    "$file" > "$WORK/dashboard.json"
  { printf '{"folderUid":"%s","overwrite":true,"dashboard":' "$FOLDER_UID"; cat "$WORK/dashboard.json"; printf '}'; } > "$WORK/payload.json"
  if url=$(grafana post /api/dashboards/db --body "@$WORK/payload.json" --query url -o tsv 2>"$WORK/error.txt"); then
    info "Imported $name -> ${GRAFANA_ENDPOINT}${url}"
  else
    warn "Could not import $name: $(tr -d '\n' < "$WORK/error.txt" | cut -c1-300)"
  fi
done
