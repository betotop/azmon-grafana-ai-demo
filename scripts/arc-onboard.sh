#!/usr/bin/env bash
# Connects the simulated on-premises servers to Azure Arc and configures them:
#   1. Sends the onboarding script to every server that is not connected yet.
#   2. Waits until Azure reports them as Connected.
#   3. Turns on the periodic update assessment of Azure Update Manager.
#   4. Installs the Azure Monitor Agent and associates the data collection rule
#      (infra/arc-machines.bicep).
#   5. Starts a first update assessment so the demo has data right away.
# The postprovision hook calls it when ENABLE_ARC is true. It is safe to run again.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env

if [ "${ARC_ENABLED:-false}" != "true" ]; then
  info "Azure Arc is not enabled (azd env set ENABLE_ARC true)"
  exit 0
fi
require AZURE_SUBSCRIPTION_ID AZURE_RESOURCE_GROUP AZURE_TENANT_ID AZURE_LOCATION \
  ARC_ONPREM_RESOURCE_GROUP ARC_ONBOARDING_CLIENT_ID ARC_DATA_COLLECTION_RULE_ID

SUB="$AZURE_SUBSCRIPTION_ID"
RG="$AZURE_RESOURCE_GROUP"
LINUX="${ARC_LINUX_SERVERS:-}"
WINDOWS="${ARC_WINDOWS_SERVERS:-}"
TIMEOUT_SECONDS=1200

WORK=$(mktemp -d)
pids=""
cleanup() {
  for pid in $pids; do kill "$pid" >/dev/null 2>&1 || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT

json_array() { # json_array a b c -> ["a","b","c"]
  out=""
  for item in "$@"; do out="${out}${out:+,}\"${item}\""; done
  printf '[%s]' "$out"
}

# --- 1. Onboarding ---------------------------------------------------------------
pending=""
for server in $LINUX; do
  if [ "$(arc_status "$server")" = "Connected" ]; then
    info "$server is already connected to Azure Arc"
    continue
  fi
  info "Connecting $server to Azure Arc (Linux)"
  az vm run-command invoke --subscription "$SUB" -g "$ARC_ONPREM_RESOURCE_GROUP" -n "$server" \
    --command-id RunShellScript --scripts @scripts/arc/onboard-linux.sh \
    --parameters "$SUB" "$RG" "$AZURE_TENANT_ID" "$AZURE_LOCATION" "$ARC_ONBOARDING_CLIENT_ID" \
    > "$WORK/$server.log" 2>&1 &
  pids="$pids $!"
  pending="$pending $server"
done
for server in $WINDOWS; do
  if [ "$(arc_status "$server")" = "Connected" ]; then
    info "$server is already connected to Azure Arc"
    continue
  fi
  info "Connecting $server to Azure Arc (Windows)"
  az vm run-command invoke --subscription "$SUB" -g "$ARC_ONPREM_RESOURCE_GROUP" -n "$server" \
    --command-id RunPowerShellScript --scripts @scripts/arc/onboard-windows.ps1 \
    --parameters "SubscriptionId=$SUB" "ResourceGroup=$RG" "TenantId=$AZURE_TENANT_ID" \
      "Location=$AZURE_LOCATION" "ClientId=$ARC_ONBOARDING_CLIENT_ID" \
    > "$WORK/$server.log" 2>&1 &
  pids="$pids $!"
  pending="$pending $server"
done

# --- 2. Wait for Connected ---------------------------------------------------------
if [ -n "$pending" ]; then
  info "Waiting for the servers to connect (the agent install takes 3 to 6 minutes)"
  started=$(date +%s)
  while [ -n "$pending" ]; do
    still=""
    for server in $pending; do
      if [ "$(arc_status "$server")" = "Connected" ]; then
        info "$server connected after $(( $(date +%s) - started )) seconds"
      else
        still="$still $server"
      fi
    done
    pending="$still"
    [ -z "$pending" ] && break
    if [ $(( $(date +%s) - started )) -ge "$TIMEOUT_SECONDS" ]; then
      for server in $pending; do
        warn "$server did not connect. Output of the run command:"
        cut -c1-400 "$WORK/$server.log" >&2 2>/dev/null || true
      done
      fail "Not every server connected to Azure Arc. Check the boot diagnostics of the VM in $ARC_ONPREM_RESOURCE_GROUP and run ./scripts/arc-onboard.sh again."
    fi
    sleep 20
  done
fi

connected_linux=""
for server in $LINUX; do connected_linux="$connected_linux $server"; done
connected_windows=""
for server in $WINDOWS; do connected_windows="$connected_windows $server"; done

# --- 3. Periodic update assessment (Azure Update Manager) -----------------------------
for server in $LINUX; do
  az rest --method patch --url "$(arc_machine_url "$server")?api-version=${ARC_API}" \
    --body '{"properties":{"osProfile":{"linuxConfiguration":{"patchSettings":{"assessmentMode":"AutomaticByPlatform"}}}}}' \
    >/dev/null || warn "Could not turn on the periodic assessment of $server"
done
for server in $WINDOWS; do
  az rest --method patch --url "$(arc_machine_url "$server")?api-version=${ARC_API}" \
    --body '{"properties":{"osProfile":{"windowsConfiguration":{"patchSettings":{"assessmentMode":"AutomaticByPlatform"}}}}}' \
    >/dev/null || warn "Could not turn on the periodic assessment of $server"
done
info "Periodic update assessment is on"

# --- 4. Azure Monitor Agent and data collection rule -----------------------------------
info "Installing the Azure Monitor Agent and associating the data collection rule (3 to 6 minutes)"
# shellcheck disable=SC2086
az deployment group create --subscription "$SUB" -g "$RG" -n arc-machines -f infra/arc-machines.bicep \
  -p location="$AZURE_LOCATION" \
     dataCollectionRuleId="$ARC_DATA_COLLECTION_RULE_ID" \
     linuxMachineNames="$(json_array $connected_linux)" \
     windowsMachineNames="$(json_array $connected_windows)" \
  -o none
info "Monitoring is configured"

# --- 5. First update assessment -------------------------------------------------------
for server in $LINUX $WINDOWS; do
  az rest --method post --url "$(arc_machine_url "$server")/assessPatches?api-version=${ARC_API}" >/dev/null 2>&1 \
    || warn "Could not start the update assessment of $server (retry with ./scripts/arc-patch.sh assess)"
done
info "Update assessment started; results appear in Azure Update Manager in a few minutes"
