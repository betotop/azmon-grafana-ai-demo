#!/usr/bin/env bash
# Turns fault injection on or off in the Contoso Orders API.
#   ./scripts/chaos.sh latency      every SQL statement takes 2-4 s
#   ./scripts/chaos.sh errors       30% of the requests fail with HTTP 500
#   ./scripts/chaos.sh dependency   receipts fail to upload to Storage (HTTP 502)
#   ./scripts/chaos.sh off          back to normal
#   ./scripts/chaos.sh status       show the current mode
# The key is never printed.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require API_URL KEY_VAULT_NAME AZURE_SUBSCRIPTION_ID

MODE="${1:-status}"
case "$MODE" in
  latency|errors|dependency|off|status) ;;
  *) fail "Usage: $0 <latency|errors|dependency|off|status>" ;;
esac

# The key lives in Key Vault (the API reads it there) and in your azd environment file
# (.azure/<env>/.env, never committed). Key Vault has no public access, so use the local copy.
KEY="${CHAOS_API_KEY:-}"
if [ -z "$KEY" ]; then
  KEY=$(az keyvault secret show --subscription "$AZURE_SUBSCRIPTION_ID" --vault-name "$KEY_VAULT_NAME" \
    --name "${CHAOS_SECRET_NAME:-chaos-api-key}" --query value -o tsv 2>/dev/null) \
    || fail "CHAOS_API_KEY is not in the azd environment and Key Vault $KEY_VAULT_NAME is not reachable from here. Run 'azd provision' again."
fi

if [ "$MODE" = "status" ]; then
  curl -sS --fail-with-body -H "x-chaos-key: $KEY" "$API_URL/admin/chaos"
else
  curl -sS --fail-with-body -X POST -H "x-chaos-key: $KEY" -H "Content-Type: application/json" \
    -d "{\"mode\":\"$MODE\"}" "$API_URL/admin/chaos"
fi
echo
[ "$MODE" = "status" ] || info "Chaos mode is now '$MODE' ($(date -u +%H:%M:%S) UTC)"
