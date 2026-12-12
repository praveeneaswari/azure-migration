<#
.SYNOPSIS
  Start/stop non-prod (dev, uat) compute so weekends don't burn money — docs/08 §3.

.DESCRIPTION
  Stop  : deallocates AKS clusters, VM scale sets and standalone VMs in the
          hub + spoke resource groups of every requested environment.
          Deallocated = compute billing stops (disk charges only).
  Start : starts everything the Stop pass deallocated.

  These three are the only pieces that keep billing after hours. Everything
  else is handled differently (see docs/08 §3):
    - App Service plan  -> keeps billing even with apps stopped; the plan is
                           reported, not touched (IaC flag: compute_options.appservice)
    - Azure Firewall    -> cannot be stopped at all; toggle deploy_firewall
    - VPN gateway       -> cannot be stopped at all; toggle deploy_connectivity
    - Container Apps    -> already scale-to-zero, nothing to do

  Scheduling: pipelines/github-actions/nonprod-schedule.yml (P5) runs this
  Friday 12:00 UTC (20:00 SGT) -> Stop, Monday 00:00 UTC (08:00 SGT) -> Start.

.PARAMETER Action
  Stop | Start

.PARAMETER Environments
  Environments to act on. Default dev,uat. 'prod' is rejected by design —
  production goes through the P1 pipeline approvals, never a cron job.

.PARAMETER Org
  Organisation prefix used in resource names (default: nw).

.PARAMETER SubscriptionId
  Optional subscription to set before acting (az account set).

.EXAMPLE
  ./automation/nonprod-start-stop.ps1 -Action Stop -WhatIf
  ./automation/nonprod-start-stop.ps1 -Action Start -Environments dev -SubscriptionId 00000000-0000-0000-0000-000000000000
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)]
  [ValidateSet('Stop', 'Start')]
  [string] $Action,

  [string[]] $Environments = @('dev', 'uat'),

  [string] $Org = 'nw',

  [string] $SubscriptionId = ''
)

$ErrorActionPreference = 'Continue'

if ($Environments -contains 'prod') {
  throw "prod must never be stopped by schedule - use the P1 pipeline with approvals (docs/04)."
}
if ($SubscriptionId) {
  az account set --subscription $SubscriptionId
  if ($LASTEXITCODE -ne 0) { throw "az account set failed for $SubscriptionId" }
}

# Run an az command. Returns the command output, or $null on failure.
# $FailHard marks an action (start/stop/deallocate) whose failure must make
# the whole script exit non-zero — list commands stay best-effort.
$script:AzFailures = @()
function Invoke-Az {
  param([string[]] $CliArgs, [switch] $FailHard)
  $out = & az @CliArgs 2>$null
  if ($LASTEXITCODE -ne 0) {
    if ($FailHard) {
      $script:AzFailures += "az $($CliArgs -join ' ') -> exit $LASTEXITCODE"
      Write-Host "  [FAIL] az $($CliArgs -join ' ') (exit $LASTEXITCODE)"
    }
    return $null
  }
  return @($out)
}

# Run an az *action* (stop/start/deallocate) and report success by exit code.
# az aks stop prints nothing on success, so judging by output (as the plain
# Invoke-Az callers do) recorded a successful stop as "(nothing to do)".
function Invoke-AzAction {
  param([string[]] $CliArgs)
  $before = $script:AzFailures.Count
  Invoke-Az -CliArgs $CliArgs -FailHard | Out-Null
  return ($script:AzFailures.Count -eq $before)
}

$target = if ($Action -eq 'Stop') { 'deallocate' } else { 'start' }
$done   = @()
$notes  = @()

foreach ($envName in $Environments) {
  $prefix = "$Org-$envName"
  foreach ($rg in @("rg-$prefix-hub", "rg-$prefix-spoke")) {

    # NOTE: assign first — a bare `Invoke-Az ... -join ''` would parse -join
    # as another argument, not as an operator.
    $exists = ((@(Invoke-Az @('group', 'exists', '--name', $rg))) -join '').Trim()
    if ($exists -ne 'true') {
      Write-Host "skip    $rg (not deployed)"
      continue
    }
    Write-Host "scanning $rg"

    # --- AKS clusters: az aks stop / az aks start (state kept 12 months) ----
    foreach ($cluster in (Invoke-Az @('aks', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv'))) {
      if (-not $cluster) { continue }
      # az aks stop/start is NOT idempotent: it fails with OperationNotAllowed
      # when the cluster is already in the target state, which would turn a
      # re-run (or the cron after a manual action) red for no reason.
      $state = ((@(Invoke-Az @('aks', 'show', '-g', $rg, '-n', $cluster,
                               '--query', 'powerState.code', '-o', 'tsv'))) -join '').Trim()
      if ($Action -eq 'Stop' -and $state -eq 'Stopped') {
        $done += "aks/$cluster -> already stopped"
        continue
      }
      if ($Action -eq 'Start' -and $state -eq 'Running') {
        $done += "aks/$cluster -> already running"
        continue
      }
      if ($PSCmdlet.ShouldProcess($cluster, "az aks $($Action.ToLower())")) {
        if (Invoke-AzAction @('aks', $Action.ToLower(), '-g', $rg, '-n', $cluster)) {
          $done += "aks/$cluster -> $($Action.ToLower())ed"
        }
      }
    }

    # --- VM scale sets: az vmss deallocate / az vmss start -------------------
    foreach ($ss in (Invoke-Az @('vmss', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv'))) {
      if (-not $ss) { continue }
      if ($PSCmdlet.ShouldProcess($ss, "az vmss $target")) {
        if (Invoke-AzAction @('vmss', $target, '-g', $rg, '-n', $ss)) {
          $done += "vmss/$ss -> $target"
        }
      }
    }

    # --- Standalone VMs (jump boxes, shared servers) -------------------------
    foreach ($vm in (Invoke-Az @('vm', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv'))) {
      if (-not $vm) { continue }
      if ($PSCmdlet.ShouldProcess($vm, "az vm $target")) {
        if (Invoke-AzAction @('vm', $target, '-g', $rg, '-n', $vm)) {
          $done += "vm/$vm -> $target"
        }
      }
    }

    # --- Things this script deliberately does NOT touch (docs/08 §3) --------
    if (Invoke-Az @('appservice', 'plan', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv')) {
      $notes += "${rg}: App Service plan keeps billing when apps are stopped (docs/08 §3). " +
                "Weekends are covered only if you set compute_options.appservice=false."
    }
    if (Invoke-Az @('network', 'firewall', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv')) {
      $notes += "${rg}: Azure Firewall cannot be stopped - it bills while provisioned. " +
                "Toggle deploy_firewall in IaC (docs/08 §2)."
    }
    if (Invoke-Az @('network', 'vnet-gateway', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv')) {
      $notes += "${rg}: VPN gateway cannot be stopped - toggle deploy_connectivity in IaC (docs/08 §2)."
    }
  }
  $notes += "${envName}: Container Apps already scale to zero - no action needed."
}

Write-Host ''
Write-Host "=== non-prod $Action summary ==="
if ($done) { $done | ForEach-Object { Write-Host "  [ok] $_" } } else { Write-Host '  (nothing to do)' }
$notes | Sort-Object -Unique | ForEach-Object { Write-Host "  [note] $_" }

# Fail closed: a failed Monday start must leave dev/uat dark AND the pipeline
# red. Previously every az failure was swallowed, so nonprod-schedule.yml went
# green even when nothing had actually started.
if ($script:AzFailures.Count -gt 0) {
  Write-Host ''
  Write-Host "=== $($script:AzFailures.Count) FAILURE(S) ===" -ForegroundColor Red
  $script:AzFailures | ForEach-Object { Write-Host "  [FAIL] $_" -ForegroundColor Red }
  if ($WhatIfPreference) {
    Write-Host '  (WhatIf — not failing the run)'
    exit 0
  }
  exit 1
}
exit 0
