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
[ "${ENABLE_ARC:-false}" = "true" ] && PROVIDERS="$PROVIDERS Microsoft.Compute Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity Microsoft.Maintenance Microsoft.PolicyInsights"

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

# 5. Azure Arc servers: VM sizes are restricted per subscription and region, so pick the
#    first allowed size of a cheapest-first list instead of failing in the middle of the deployment.
if [ "${ENABLE_ARC:-false}" = "true" ] && command -v azd >/dev/null 2>&1 \
  && { [ -z "${ARC_LINUX_VM_SIZE:-}" ] || [ -z "${ARC_WINDOWS_VM_SIZE:-}" ]; }; then
  info "Looking for VM sizes allowed in $LOCATION for the simulated on-premises servers"
  allowed=$(az rest --method get \
    --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Compute/skus?api-version=2021-07-01&\$filter=location eq '$LOCATION'" \
    --query "value[?resourceType=='virtualMachines' && length(restrictions)==\`0\`].name" -o tsv 2>/dev/null || true)
  pick() { # pick <candidates...> -> first candidate that is allowed
    for size in "$@"; do
      if printf '%s\n' "$allowed" | grep -qx "$size"; then
        echo "$size"
        return
      fi
    done
  }
  if [ -z "$allowed" ]; then
    warn "Could not list the VM sizes; the template defaults will be used."
  else
    if [ -z "${ARC_LINUX_VM_SIZE:-}" ]; then
      size=$(pick Standard_B2als_v2 Standard_B2ls_v2 Standard_B2s Standard_D2als_v7 Standard_D2als_v6 Standard_D2ls_v5 Standard_D2as_v5 Standard_D2s_v5 Standard_D2s_v4 Standard_D2s_v3)
      [ -n "$size" ] || fail "No small VM size is allowed in $LOCATION. Set one yourself: azd env set ARC_LINUX_VM_SIZE <size>"
      azd env set ARC_LINUX_VM_SIZE "$size"
      info "Linux servers will use $size"
    fi
    if [ -z "${ARC_WINDOWS_VM_SIZE:-}" ]; then
      size=$(pick Standard_B2as_v2 Standard_B2s_v2 Standard_B2ms Standard_D2as_v7 Standard_D2as_v6 Standard_D2as_v5 Standard_D2s_v5 Standard_D2s_v4 Standard_D2s_v3)
      [ -n "$size" ] || fail "No small VM size is allowed in $LOCATION. Set one yourself: azd env set ARC_WINDOWS_VM_SIZE <size>"
      azd env set ARC_WINDOWS_VM_SIZE "$size"
      info "Windows servers will use $size"
    fi
  fi
fi

# 6. Azure Arc servers that are already connected: once the guest agent of a VM is off, Azure
#    cannot apply an update to it and the deployment would wait forever. The template leaves
#    those VMs out, so every run after the first one stays fast.
if [ "${ENABLE_ARC:-false}" = "true" ] && command -v azd >/dev/null 2>&1; then
  main_rg="${AZURE_RESOURCE_GROUP:-rg-${AZURE_ENV_NAME:-}}"
  onboarded=$(az resource list --subscription "$SUB" -g "$main_rg" \
    --resource-type Microsoft.HybridCompute/machines --query "[].name" -o tsv 2>/dev/null | tr '\n' ' ' | sed 's/ *$//' || true)
  azd env set ARC_ONBOARDED_SERVERS "$onboarded"
  [ -n "$onboarded" ] && info "Servers already connected to Azure Arc (their VMs are not redeployed): $onboarded"
fi

info "Preflight passed"
