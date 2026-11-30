#!/usr/bin/env bash
# Incidents on the simulated on-premises servers.
#
#   ./scripts/arc-chaos.sh cpu <server> [minutes]   Saturates the CPU (default 10 minutes).
#                                                   Uses the Azure Arc run command (PREVIEW):
#                                                   no VPN, no inbound port, no credentials.
#   ./scripts/arc-chaos.sh stop <server>            Ends the CPU load before its time.
#   ./scripts/arc-chaos.sh offline <server|all>     Powers the server off (deallocates the VM
#                                                   that plays the role of the hardware). Use
#                                                   "all" between demos to stop paying for compute.
#   ./scripts/arc-chaos.sh online <server|all>      Powers it on again.
#   ./scripts/arc-chaos.sh status                   Connection status of every server.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require_arc

MODE="${1:-status}"
SERVER="${2:-}"
MINUTES="${3:-10}"
ALL="${ARC_LINUX_SERVERS:-} ${ARC_WINDOWS_SERVERS:-}"

need_server() {
  [ -n "$SERVER" ] || fail "Name a server: $ALL"
  [ -n "$(arc_os "$SERVER")" ] || fail "$SERVER is not a server of this demo: $ALL"
}

targets() { # sets $list to every server ("all") or to the one that was named
  if [ "$SERVER" = "all" ]; then
    list="$ALL"
  else
    need_server
    list="$SERVER"
  fi
}

run_command() { # run_command <name> <script without double quotes or backslashes>
  az rest --method put \
    --url "$(arc_machine_url "$SERVER")/runCommands/$1?api-version=${ARC_API}" \
    --body "{\"location\":\"${AZURE_LOCATION}\",\"properties\":{\"source\":{\"script\":\"$2\"},\"asyncExecution\":true,\"timeoutInSeconds\":300}}" \
    --query "properties.provisioningState" -o tsv
}

case "$MODE" in
  status)
    printf '%-18s %-14s %s\n' SERVER STATUS "LAST STATUS CHANGE"
    for server in $ALL; do
      line=$(az rest --method get --url "$(arc_machine_url "$server")?api-version=${ARC_API}" \
        --query "[properties.status, properties.lastStatusChange]" -o tsv 2>/dev/null | tr '\n' ' ' || true)
      # shellcheck disable=SC2086
      set -- $line
      printf '%-18s %-14s %s\n' "$server" "${1:-not-found}" "${2:-}"
    done
    ;;

  cpu)
    need_server
    case "$MINUTES" in ''|*[!0-9]*) fail "Minutes must be a number." ;; esac
    seconds=$((MINUTES * 60))
    stamp=$(date +%s)
    # The Azure Arc agent caps the CPU of whatever runs inside its extensions, so the load
    # starts outside of them: transient systemd units on Linux, a scheduled task on Windows.
    if [ "$(arc_os "$SERVER")" = "linux" ]; then
      script="logger -t arc-demo -p user.warning 'chaos: cpu stress started for ${MINUTES} minutes'; for i in \$(seq \$(nproc)); do systemd-run --unit=arc-demo-chaos-${stamp}-\$i --collect timeout ${seconds} sh -c 'yes > /dev/null'; done; systemd-run --unit=arc-demo-chaos-${stamp}-end --collect --on-active=${seconds} logger -t arc-demo -p user.notice 'chaos: cpu stress finished'"
    else
      script="Write-EventLog -LogName Application -Source arc-demo -EntryType Warning -EventId 1001 -Message 'chaos: cpu stress started for ${MINUTES} minutes'; \$work = '-NoProfile -Command \$end = (Get-Date).AddMinutes(${MINUTES}); 1..[Environment]::ProcessorCount | ForEach-Object { Start-Job -ScriptBlock { param(\$e) while ((Get-Date) -lt \$e) { } } -ArgumentList \$end } | Wait-Job | Out-Null; Write-EventLog -LogName Application -Source arc-demo -EntryType Information -EventId 1002 -Message ''chaos: cpu stress finished'''; \$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument \$work; \$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest; Register-ScheduledTask -TaskName 'ArcDemoChaos' -Action \$action -Principal \$principal -Force | Out-Null; Start-ScheduledTask -TaskName 'ArcDemoChaos'"
    fi
    info "Saturating the CPU of $SERVER for $MINUTES minutes through the Azure Arc run command"
    run_command "chaos-cpu-${stamp}" "$script"
    info "The alert onprem-server-cpu-high fires in a few minutes. To end it sooner: ./scripts/arc-chaos.sh stop $SERVER"
    ;;

  stop)
    need_server
    if [ "$(arc_os "$SERVER")" = "linux" ]; then
      script="systemctl stop 'arc-demo-chaos-*.service' 'arc-demo-chaos-*.timer'; logger -t arc-demo -p user.notice 'chaos: cpu stress stopped'"
    else
      script="Stop-ScheduledTask -TaskName 'ArcDemoChaos'; Write-EventLog -LogName Application -Source arc-demo -EntryType Information -EventId 1003 -Message 'chaos: cpu stress stopped'"
    fi
    info "Stopping the CPU load on $SERVER"
    run_command "chaos-stop-$(date +%s)" "$script"
    ;;

  offline)
    targets
    for server in $list; do
      info "Powering off $server"
      az vm deallocate --subscription "$AZURE_SUBSCRIPTION_ID" -g "$ARC_ONPREM_RESOURCE_GROUP" -n "$server" --no-wait
    done
    info "The alert onprem-server-heartbeat-lost fires in about 8 minutes and Azure Arc shows Disconnected in about 13. A powered-off server has no compute cost."
    ;;

  online)
    targets
    for server in $list; do
      info "Powering on $server"
      az vm start --subscription "$AZURE_SUBSCRIPTION_ID" -g "$ARC_ONPREM_RESOURCE_GROUP" -n "$server" --no-wait
    done
    info "Each server reconnects to Azure Arc by itself in about 6 minutes."
    ;;

  *)
    fail "Usage: ./scripts/arc-chaos.sh <cpu|stop|offline|online|status> [server] [minutes]"
    ;;
esac
