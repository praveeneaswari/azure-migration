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

# Run an az command; returns $null on failure (list commands are best-effort).
function Invoke-Az {
  param([string[]] $CliArgs)
  $out = & az @CliArgs 2>$null
  if ($LASTEXITCODE -ne 0) { return $null }
  return @($out)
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
      if ($PSCmdlet.ShouldProcess($cluster, "az aks $($Action.ToLower())")) {
        Invoke-Az @('aks', $Action.ToLower(), '-g', $rg, '-n', $cluster)
        $done += "aks/$cluster -> $($Action.ToLower())ed"
      }
    }

    # --- VM scale sets: az vmss deallocate / az vmss start -------------------
    foreach ($ss in (Invoke-Az @('vmss', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv'))) {
      if (-not $ss) { continue }
      if ($PSCmdlet.ShouldProcess($ss, "az vmss $target")) {
        Invoke-Az @('vmss', $target, '-g', $rg, '-n', $ss)
        $done += "vmss/$ss -> $target"
      }
    }

    # --- Standalone VMs (jump boxes, shared servers) -------------------------
    foreach ($vm in (Invoke-Az @('vm', 'list', '-g', $rg, '--query', '[].name', '-o', 'tsv'))) {
      if (-not $vm) { continue }
      if ($PSCmdlet.ShouldProcess($vm, "az vm $target")) {
        Invoke-Az @('vm', $target, '-g', $rg, '-n', $vm)
        $done += "vm/$vm -> $target"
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
