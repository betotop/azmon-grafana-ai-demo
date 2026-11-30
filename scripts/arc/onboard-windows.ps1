# Runs INSIDE a simulated on-premises Windows server (an Azure VM) and connects it to Azure Arc.
# scripts/arc-onboard.sh sends it through the Azure VM run command; do not run it on your laptop.
#
# It follows "Evaluate Azure Arc-enabled servers on an Azure virtual machine":
#   https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine
#
# No secret is involved. While the instance metadata service (IMDS) is still reachable, the
# script asks it for a token of the onboarding managed identity (role: Azure Connected Machine
# Onboarding) and hands that token to `azcmagent connect`. After that the server no longer
# behaves like an Azure VM: guest agent off, IMDS blocked.
param(
    [Parameter(Mandatory = $true)][string]$SubscriptionId,
    [Parameter(Mandatory = $true)][string]$ResourceGroup,
    [Parameter(Mandatory = $true)][string]$TenantId,
    [Parameter(Mandatory = $true)][string]$Location,
    [Parameter(Mandatory = $true)][string]$ClientId,
    [string]$Run = 'false'
)

$workDir = 'C:\ArcDemo'
$taskName = 'ArcDemoOnboard'

if ($Run -ne 'true') {
    # First pass, started by the run command. The real work stops the Azure guest agent, which
    # would kill the run command itself, so it continues in a scheduled task running as SYSTEM.
    New-Item -ItemType Directory -Force -Path $workDir | Out-Null
    Copy-Item -Path $PSCommandPath -Destination "$workDir\onboard.ps1" -Force
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File $workDir\onboard.ps1 -Run true " +
        "-SubscriptionId $SubscriptionId -ResourceGroup $ResourceGroup -TenantId $TenantId " +
        "-Location $Location -ClientId $ClientId"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName
    Write-Output "Azure Arc onboarding started in the background. Log: $workDir\onboard.log"
    exit 0
}

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Start-Transcript -Path "$workDir\onboard.log" -Append | Out-Null
Write-Output "=== onboarding $env:COMPUTERNAME ==="

$agent = "$env:ProgramW6432\AzureConnectedMachineAgent\azcmagent.exe"
if ((Test-Path $agent) -and ((& $agent show | Out-String) -match 'Agent Status\s*:\s*Connected')) {
    Write-Output 'Already connected to Azure Arc.'
    Stop-Transcript | Out-Null
    exit 0
}

# Give the run command time to report back before the guest agent is stopped.
Start-Sleep -Seconds 45

$imds = 'http://169.254.169.254/metadata'
$headers = @{ Metadata = 'true' }

# 1. Token and tags from IMDS, while it is still reachable.
$token = $null
foreach ($attempt in 1..20) {
    try {
        $uri = "$imds/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fmanagement.azure.com%2F&client_id=$ClientId"
        $token = (Invoke-RestMethod -Headers $headers -Uri $uri -UseBasicParsing).access_token
        if ($token) { break }
    }
    catch {
        Write-Output "Waiting for the managed identity token (attempt $attempt)"
        Start-Sleep -Seconds 15
    }
}
if (-not $token) { throw 'Could not get a token for the onboarding identity.' }

$compute = Invoke-RestMethod -Headers $headers -Uri "$imds/instance/compute?api-version=2021-02-01" -UseBasicParsing
$tags = ($compute.tagsList |
    Where-Object { $_.name -notlike 'azd-*' } |
    ForEach-Object { "$($_.name)='$($_.value)'" }) -join ','
Write-Output "Tags: $tags"

# 2. Stop behaving like an Azure VM.
[System.Environment]::SetEnvironmentVariable('MSFT_ARC_TEST', 'true', [System.EnvironmentVariableTarget]::Machine)
$env:MSFT_ARC_TEST = 'true'
Set-Service WindowsAzureGuestAgent -StartupType Disabled
Stop-Service WindowsAzureGuestAgent -Force
if (-not (Get-NetFirewallRule -Name BlockAzureIMDS -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name BlockAzureIMDS -DisplayName 'Block access to Azure IMDS' -Enabled True `
        -Profile Any -Direction Outbound -Action Block -RemoteAddress 169.254.169.254, 169.254.169.253 | Out-Null
}

# 3. Install the Connected Machine agent and connect.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$msi = "$workDir\AzureConnectedMachineAgent.msi"
Invoke-WebRequest -Uri 'https://aka.ms/AzureConnectedMachineAgent' -OutFile $msi -UseBasicParsing
$setup = Start-Process msiexec.exe -Wait -PassThru -ArgumentList @('/i', $msi, '/qn', '/l*v', "$workDir\azcmagent-setup.log")
if ($setup.ExitCode -ne 0) { throw "The Connected Machine agent installer failed with exit code $($setup.ExitCode)." }

& $agent connect `
    --access-token $token `
    --subscription-id $SubscriptionId `
    --resource-group $ResourceGroup `
    --tenant-id $TenantId `
    --location $Location `
    --resource-name $env:COMPUTERNAME `
    --cloud AzureCloud `
    --tags $tags
if ($LASTEXITCODE -ne 0) { throw "azcmagent connect failed with exit code $LASTEXITCODE." }

if (-not [System.Diagnostics.EventLog]::SourceExists('arc-demo')) {
    New-EventLog -LogName Application -Source 'arc-demo'
}
Write-EventLog -LogName Application -Source 'arc-demo' -EntryType Information -EventId 1000 -Message 'Server connected to Azure Arc'
Write-Output '=== connected ==='
Stop-Transcript | Out-Null
