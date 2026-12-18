# Lightweight tests for Invoke-JmlSync.ps1. No dependencies beyond PowerShell 7.
# Runs the sync in -WhatIf mode and normal mode against a temporary folder and
# checks the expected counts and the JSON audit log.
#
# Usage: pwsh ./Test-JmlSync.ps1

$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot 'Invoke-JmlSync.ps1'
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("jml-test-" + [guid]::NewGuid())
$expectedFiles = 'joiners.csv', 'movers.csv', 'leavers.csv', 'jml-audit-summary.md', 'jml-audit-log.json'
$passed = 0
$failed = 0

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    if ("$Expected" -eq "$Actual") {
        Write-Host "  PASS  $Name"
        $script:passed++
    }
    else {
        Write-Host "  FAIL  $Name (expected '$Expected', got '$Actual')"
        $script:failed++
    }
}

try {
    Write-Host ''
    Write-Host 'JML sync tests'
    Write-Host ('-' * 50)

    # 1. Dry run writes nothing.
    $dryRun = Join-Path $temp 'dry-run'
    & $script -WhatIf -OutputDirectory $dryRun -AsOfDate 2026-12-18 6>$null *>$null
    Assert-Equal 'WhatIf does not create the output folder' $false (Test-Path -LiteralPath $dryRun)

    # 2. Normal run writes every output file.
    $out = Join-Path $temp 'run'
    & $script -OutputDirectory $out -AsOfDate 2026-12-18 *> $null
    foreach ($file in $expectedFiles) {
        Assert-Equal "Normal run writes $file" $true (Test-Path -LiteralPath (Join-Path $out $file))
    }

    # 3. Exact counts from the CSV outputs (header row excluded).
    Assert-Equal 'Joiners = 2' 2 @(Import-Csv (Join-Path $out 'joiners.csv')).Count
    Assert-Equal 'Movers = 1' 1 @(Import-Csv (Join-Path $out 'movers.csv')).Count
    $leavers = @(Import-Csv (Join-Path $out 'leavers.csv'))
    Assert-Equal 'Leavers (terminated) = 1' 1 @($leavers | Where-Object LeaverType -eq 'Terminated').Count
    Assert-Equal 'Orphans = 1' 1 @($leavers | Where-Object LeaverType -ne 'Terminated').Count

    # 4. JSON audit log is valid and matches the counts.
    $log = $null
    try { $log = Get-Content -LiteralPath (Join-Path $out 'jml-audit-log.json') -Raw | ConvertFrom-Json } catch { }
    Assert-Equal 'Audit log is valid JSON' $true ($null -ne $log)
    if ($log) {
        Assert-Equal 'Audit log Joiners = 2' 2 $log.Counts.Joiners
        Assert-Equal 'Audit log Movers = 1' 1 $log.Counts.Movers
        Assert-Equal 'Audit log Leavers = 1' 1 $log.Counts.Leavers
        Assert-Equal 'Audit log Orphans = 1' 1 $log.Counts.Orphans
        Assert-Equal 'Audit log joiners array length = 2' 2 @($log.Joiners).Count
        Assert-Equal 'Audit log orphans array length = 1' 1 @($log.Orphans).Count
        Assert-Equal 'Audit log has a timestamp' $true ([bool]$log.GeneratedAt)
    }
}
finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}

Write-Host ''
Write-Host "Passed: $passed  Failed: $failed"
Write-Host ''
if ($failed) { exit 1 }
