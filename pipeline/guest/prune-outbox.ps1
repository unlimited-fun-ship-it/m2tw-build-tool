<#
.SYNOPSIS
  Keep only the named run outboxes under <PipelineRoot>\outbox.

.DESCRIPTION
  The host decides which guest outboxes may stay (default: only the main 2022
  branch build) and passes their run ids as a comma-separated list. Every other
  <run-id> directory is removed. Run ids not present on disk are ignored.

  Called by rex-build.sh after the host has published a run, and by
  rex-cleanup.sh --guest. -DryRun only reports what would be removed.

  Exit codes: 0 ok, 2 usage.

.PARAMETER KeepNames
  Comma-separated run ids to keep. Empty (the default) removes every outbox.

.PARAMETER PipelineRoot
  Guest pipeline root; the outbox lives in <PipelineRoot>\outbox.

.PARAMETER DryRun
  Report only; do not delete.
#>
[CmdletBinding()]
param(
    [string]$KeepNames = '',
    [string]$PipelineRoot = 'F:\m2tw-ci',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$outbox = Join-Path $PipelineRoot 'outbox'
$keep = @()
if ($KeepNames.Trim().Length -gt 0) {
    $keep = @($KeepNames.Split(',') |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_.Length -gt 0 })
}

$kept = @()
$removed = @()
$wouldRemove = @()

if (Test-Path -LiteralPath $outbox) {
    foreach ($dir in @(Get-ChildItem -LiteralPath $outbox -Directory -ErrorAction SilentlyContinue)) {
        if ($keep -contains $dir.Name) {
            $kept += $dir.Name
            continue
        }
        if ($DryRun) {
            $wouldRemove += $dir.Name
            Write-Host "WOULD_REMOVE $($dir.Name)"
            continue
        }
        try {
            Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop
            $removed += $dir.Name
        } catch {
            Write-Host "WARN could not remove $($dir.Name): $($_.Exception.Message)"
        }
    }
} else {
    Write-Host "OUTBOX missing: $outbox"
}

Write-Host ("PRUNE_KEPT=" + ($kept -join ','))
Write-Host ("PRUNE_REMOVED=" + ($removed -join ','))
Write-Host ("PRUNE_WOULD_REMOVE=" + ($wouldRemove -join ','))
exit 0
