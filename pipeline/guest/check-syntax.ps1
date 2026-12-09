<#
.SYNOPSIS
  Parse-check one or more PowerShell scripts (syntax only).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$Path
)

$bad = 0
$items = @()
foreach ($entry in $Path) { $items += ($entry -split ',') }
foreach ($item in $items) {
    $tokens = $null
    $errors = $null
    if (-not (Test-Path -LiteralPath $item)) {
        Write-Host "MISSING $item"
        $bad = 1
        continue
    }
    [System.Management.Automation.Language.Parser]::ParseFile($item, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors -and $errors.Count -gt 0) {
        Write-Host "PARSE FAIL $item"
        foreach ($error in $errors) {
            Write-Host ("  line {0}: {1}" -f $error.Extent.StartLineNumber, $error.Message)
        }
        $bad = 1
    } else {
        Write-Host "PARSE OK $item"
    }
}
exit $bad
