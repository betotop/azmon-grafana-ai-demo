#!/usr/bin/env bash
# Azure Update Manager on the Azure Arc-enabled servers.
#
#   ./scripts/arc-patch.sh status              Pending updates per server (Azure Resource Graph).
#   ./scripts/arc-patch.sh assess [server]     Checks for updates now (default: every server).
#   ./scripts/arc-patch.sh install <server>    Installs Critical and Security updates now.
#                                              The server restarts if an update requires it.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require_arc

MODE="${1:-status}"
SERVER="${2:-}"
ALL="${ARC_LINUX_SERVERS:-} ${ARC_WINDOWS_SERVERS:-}"

case "$MODE" in
  status)
    query="patchassessmentresources | where type =~ 'microsoft.hybridcompute/machines/patchassessmentresults' | where resourceGroup =~ '${AZURE_RESOURCE_GROUP}' | extend c = properties.availablePatchCountByClassification | project Server = tostring(split(id, '/')[8]), OS = tostring(properties.osType), Assessment = tostring(properties.status), Critical = coalesce(toint(c.critical), 0), Security = coalesce(toint(c.security), 0), Other = coalesce(toint(c.other), 0) + coalesce(toint(c.updates), 0) + coalesce(toint(c.updateRollup), 0) + coalesce(toint(c.featurePack), 0) + coalesce(toint(c.servicePack), 0) + coalesce(toint(c.definition), 0) + coalesce(toint(c.tools), 0), RebootPending = tobool(properties.rebootPending), LastAssessment = tostring(properties.lastModifiedDateTime) | order by Server asc"
    az rest --method post \
      --url "https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01" \
      --body "{\"subscriptions\":[\"${AZURE_SUBSCRIPTION_ID}\"],\"query\":\"${query}\"}" \
      --query "data" -o table
    ;;

  assess)
    for server in ${SERVER:-$ALL}; do
      [ -n "$(arc_os "$server")" ] || fail "$server is not a server of this demo: $ALL"
      az rest --method post --url "$(arc_machine_url "$server")/assessPatches?api-version=${ARC_API}" >/dev/null
      info "Update assessment started on $server"
    done
    info "Results in 2 to 5 minutes: ./scripts/arc-patch.sh status"
    ;;

  install)
    [ -n "$SERVER" ] || fail "Name a server: $ALL"
    os=$(arc_os "$SERVER")
    [ -n "$os" ] || fail "$SERVER is not a server of this demo: $ALL"
    info "Installing Critical and Security updates on $SERVER (restarts if required)"
    az rest --method post --url "$(arc_machine_url "$SERVER")/installPatches?api-version=${ARC_API}" \
      --body "{\"maximumDuration\":\"PT2H\",\"rebootSetting\":\"IfRequired\",\"${os}Parameters\":{\"classificationsToInclude\":[\"Critical\",\"Security\"]}}" \
      >/dev/null
    info "Installation started. Follow it in the portal: the server > Updates > History."
    ;;

  *)
    fail "Usage: ./scripts/arc-patch.sh <status|assess|install> [server]"
    ;;
esac
