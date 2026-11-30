#!/usr/bin/env bash
# Runs INSIDE a simulated on-premises Linux server (an Azure VM) and connects it to Azure Arc.
# scripts/arc-onboard.sh sends it through the Azure VM run command; do not run it on your laptop.
#
# It follows "Evaluate Azure Arc-enabled servers on an Azure virtual machine":
#   https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine
#
# No secret is involved. While the instance metadata service (IMDS) is still reachable, the
# script asks it for a token of the onboarding managed identity (role: Azure Connected Machine
# Onboarding) and hands that token to `azcmagent connect`. After that the server no longer
# behaves like an Azure VM: guest agent off, IMDS blocked.
#
# Usage: onboard-linux.sh <subscriptionId> <resourceGroup> <tenantId> <location> <identityClientId>
set -euo pipefail

WORKDIR=/opt/arc-demo
LOG=/var/log/arc-demo-onboard.log

if [ "${ARC_DEMO_BACKGROUND:-}" != "1" ]; then
  # First pass, started by the run command. The real work stops the Azure guest agent, which
  # would kill the run command itself, so it continues in a transient systemd unit. The
  # second pass is marked with an environment variable, not with an argument: the run
  # command prepends a line to the script that resets the positional parameters.
  mkdir -p "$WORKDIR"
  install -m 700 "$0" "$WORKDIR/onboard.sh"
  systemctl reset-failed arc-demo-onboard.service >/dev/null 2>&1 || true
  systemd-run --unit=arc-demo-onboard --collect --setenv=ARC_DEMO_BACKGROUND=1 \
    /bin/bash "$WORKDIR/onboard.sh" "$@"
  echo "Azure Arc onboarding started in the background. Log: $LOG"
  exit 0
fi

SUBSCRIPTION_ID=$1
RESOURCE_GROUP=$2
TENANT_ID=$3
LOCATION=$4
CLIENT_ID=$5

exec >>"$LOG" 2>&1

# Progress also goes to the serial console, so it can be read from outside once the guest
# agent is off: az vm boot-diagnostics get-boot-log -g <onprem-rg> -n <server>
say() {
  echo "$(date -u +%FT%TZ) $*"
  echo "arc-demo: $*" > /dev/console 2>/dev/null || true
}
trap 'say "onboarding FAILED near line $LINENO (see $LOG)"' ERR

say "onboarding $(hostname)"

if command -v azcmagent >/dev/null 2>&1 && azcmagent show 2>/dev/null | grep -Eq 'Agent Status[[:space:]]*:[[:space:]]*Connected'; then
  say "already connected to Azure Arc"
  exit 0
fi

# Give the run command time to report back before the guest agent is stopped.
sleep 30

IMDS="http://169.254.169.254/metadata"

# 1. Token and tags from IMDS, while it is still reachable.
token=""
for attempt in $(seq 1 20); do
  token=$(curl -sf -H Metadata:true \
    "$IMDS/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fmanagement.azure.com%2F&client_id=$CLIENT_ID" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["access_token"])' 2>/dev/null) && [ -n "$token" ] && break
  say "waiting for the managed identity token (attempt $attempt)"
  sleep 15
done
[ -n "$token" ] || { say "could not get a token for the onboarding identity"; exit 1; }

# "key1:value1;key2:value2" -> "key1='value1',key2='value2'" (the format of azcmagent --tags).
vm_tags=$(curl -sf -H Metadata:true "$IMDS/instance/compute/tags?api-version=2021-02-01&format=text" || true)
arc_tags=$(printf '%s' "$vm_tags" | tr ';' '\n' | grep -v '^azd-' | sed "s/^\([^:]*\):\(.*\)$/\1='\2'/" | paste -sd, -)
say "tags: $arc_tags"

# 2. Stop behaving like an Azure VM.
export MSFT_ARC_TEST=true
systemctl set-environment MSFT_ARC_TEST=true
grep -q '^MSFT_ARC_TEST=' /etc/environment || echo 'MSFT_ARC_TEST=true' >> /etc/environment
systemctl stop walinuxagent
systemctl disable walinuxagent
ufw --force enable
ufw deny out from any to 169.254.169.254
ufw deny out from any to 169.254.169.253
ufw default allow incoming

say "guest agent stopped and IMDS blocked"

# 3. Azure Update Manager decides when patches are installed, not unattended-upgrades. A new
#    Ubuntu VM starts patching itself a few minutes after the first boot: stop that run too,
#    or it holds the package lock for a long time and leaves nothing to show in the demo.
cat > /etc/apt/apt.conf.d/99-arc-demo-no-unattended-upgrades <<'EOF'
APT::Periodic::Unattended-Upgrade "0";
EOF
cloud-init status --wait >/dev/null 2>&1 || true
systemctl disable --now apt-daily-upgrade.timer unattended-upgrades.service >/dev/null 2>&1 || true
systemctl stop apt-daily-upgrade.service apt-daily.service >/dev/null 2>&1 || true
waited=0
while fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock >/dev/null 2>&1; do
  say "waiting for the package manager lock (${waited}s)"
  sleep 10
  waited=$((waited + 10))
done
dpkg --configure -a || true

# 4. Install the Connected Machine agent and connect.
say "installing the Connected Machine agent"

curl -sSL --retry 5 https://aka.ms/azcmagent -o "$WORKDIR/install_linux_azcmagent.sh"
bash "$WORKDIR/install_linux_azcmagent.sh"

say "connecting to Azure Arc"
azcmagent connect \
  --access-token "$token" \
  --subscription-id "$SUBSCRIPTION_ID" \
  --resource-group "$RESOURCE_GROUP" \
  --tenant-id "$TENANT_ID" \
  --location "$LOCATION" \
  --resource-name "$(hostname)" \
  --cloud AzureCloud \
  --tags "$arc_tags"

logger -t arc-demo -p user.notice "Server connected to Azure Arc"
say "connected to Azure Arc"
