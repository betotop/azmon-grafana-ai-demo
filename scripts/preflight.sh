#!/usr/bin/env bash
# preprovision hook: fails fast on the problems that otherwise surface 10 minutes into a deployment.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh

command -v az >/dev/null 2>&1 || fail "Azure CLI (az) is required: https://aka.ms/azcli"
az account show >/dev/null 2>&1 || fail "Run 'az login' first."
require AZURE_SUBSCRIPTION_ID AZURE_LOCATION

SUB="$AZURE_SUBSCRIPTION_ID"
LOCATION="$AZURE_LOCATION"
info "Preflight for subscription $SUB in $LOCATION"

# 1. Resource providers. ARM registers most of them on demand, but an explicit check
#    gives a clear error in sandboxes where registration is not allowed.
PROVIDERS="Microsoft.OperationalInsights Microsoft.Insights Microsoft.AlertsManagement Microsoft.Monitor Microsoft.Dashboard Microsoft.App Microsoft.ContainerRegistry Microsoft.Sql Microsoft.Storage Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.Network"
[ "${ENABLE_OPENAI:-false}" = "true" ] && PROVIDERS="$PROVIDERS Microsoft.CognitiveServices"
[ "${ENABLE_AKS:-false}" = "true" ] && PROVIDERS="$PROVIDERS Microsoft.ContainerService"
[ "${ENABLE_LOAD_TESTING:-false}" = "true" ] && PROVIDERS="$PROVIDERS Microsoft.LoadTestService"

for provider in $PROVIDERS; do
  state=$(az provider show --subscription "$SUB" -n "$provider" --query registrationState -o tsv 2>/dev/null || echo "Unknown")
  if [ "$state" != "Registered" ]; then
    info "Registering resource provider $provider (current state: $state)"
    az provider register --subscription "$SUB" -n "$provider" --wait >/dev/null \
      || fail "Could not register $provider. Ask a subscription Owner to register it."
  fi
done

# 2. Azure SQL is restricted per region in many internal and sandbox subscriptions.
sql_status=$(az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Sql/locations/$LOCATION/capabilities?api-version=2023-08-01-preview" \
  --query status -o tsv 2>/dev/null || echo "Unknown")
case "$sql_status" in
  Available|Default) info "Azure SQL is available in $LOCATION" ;;
  Unknown) warn "Could not verify Azure SQL availability in $LOCATION; continuing." ;;
  *) fail "Azure SQL cannot be provisioned in $LOCATION for this subscription (status: $sql_status). Pick another region: azd env set AZURE_LOCATION <region>" ;;
esac

# 3. The Azure Copilot Observability Agent is documented for these regions only.
case "$LOCATION" in
  australiaeast|canadacentral|centralus|eastasia|eastus|southcentralus|uksouth|westcentralus|westeurope) ;;
  *) warn "$LOCATION is not in the documented region list of the Azure Copilot Observability Agent. Grafana, alerts and dashboards work; the agent acts of the demo may not." ;;
esac

# 4. Key that protects /admin/chaos: generated once per azd environment. Bicep stores it in
#    Key Vault for the API; the local copy lets scripts/chaos.sh work although Key Vault is private.
if [ -z "${CHAOS_API_KEY:-}" ] && command -v azd >/dev/null 2>&1; then
  key=$(openssl rand -hex 24 2>/dev/null || od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
  azd env set CHAOS_API_KEY "$key"
  info "Generated the chaos key for this environment"
fi

info "Preflight passed"
