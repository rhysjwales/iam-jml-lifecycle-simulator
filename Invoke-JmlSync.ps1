<#
.SYNOPSIS
    Simulates a joiner, mover and leaver (JML) sync between an HR snapshot and a directory export.

.DESCRIPTION
    Compares an HR snapshot with the current directory accounts and works out the
    access changes that an identity lifecycle process would make:

      Joiners  People in HR who are not terminated and have no directory account.
               Lists the baseline RBAC roles to provision.
      Movers   People whose department or job title differs from the directory.
               Lists the roles to add and the roles to revoke.
      Leavers  People marked Terminated in HR whose account is still enabled,
               plus orphaned accounts that are enabled but missing from HR.

    Expected roles come from the RBAC role matrix: baseline roles for everyone,
    plus department roles, plus any job title roles.

    Writes joiners.csv, movers.csv, leavers.csv, jml-audit-summary.md and a
    structured jml-audit-log.json. Nothing in the directory is changed; this is
    a report only.

    Use -WhatIf for a dry run: the sync is calculated and summarised on screen,
    the files that would be written are listed, and nothing is written.

.PARAMETER HrSnapshot
    HR snapshot CSV. Default is ./data/hr-snapshot.csv.

.PARAMETER DirectoryExport
    Current directory CSV. Roles are separated by semicolons. Default is ./data/current-directory.csv.

.PARAMETER RoleMatrix
    RBAC role matrix JSON. Default is ./data/rbac-role-matrix.json.

.PARAMETER OutputDirectory
    Folder for the output files. Default is ./output.

.PARAMETER AsOfDate
    Date shown in the audit summary, yyyy-MM-dd. Defaults to today.

.EXAMPLE
    pwsh ./Invoke-JmlSync.ps1

.EXAMPLE
    pwsh ./Invoke-JmlSync.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$HrSnapshot = (Join-Path $PSScriptRoot 'data/hr-snapshot.csv'),
    [string]$DirectoryExport = (Join-Path $PSScriptRoot 'data/current-directory.csv'),
    [string]$RoleMatrix = (Join-Path $PSScriptRoot 'data/rbac-role-matrix.json'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'output'),
    [string]$AsOfDate = (Get-Date -Format 'yyyy-MM-dd')
)

$ErrorActionPreference = 'Stop'

foreach ($path in $HrSnapshot, $DirectoryExport, $RoleMatrix) {
    if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }
}

$hr = @(Import-Csv -LiteralPath $HrSnapshot)
$directory = @(Import-Csv -LiteralPath $DirectoryExport)
$matrix = Get-Content -LiteralPath $RoleMatrix -Raw | ConvertFrom-Json

# Look up directory accounts by EmployeeId.
$accounts = @{}
foreach ($account in $directory) { $accounts[$account.EmployeeId] = $account }
$hrIds = @($hr.EmployeeId)

# Works out the roles a person should have from the RBAC matrix.
function Get-ExpectedRoles {
    param($Person)
    $roles = [System.Collections.Generic.List[string]]::new()
    foreach ($role in $matrix.BaselineRoles) { $roles.Add($role) }
    $deptRoles = $matrix.DepartmentRoles.($Person.Department)
    foreach ($role in $deptRoles) { if ($role) { $roles.Add($role) } }
    $titleRoles = $matrix.JobTitleRoles.($Person.JobTitle)
    foreach ($role in $titleRoles) { if ($role) { $roles.Add($role) } }
    return @($roles | Select-Object -Unique)
}

# Splits a semicolon-separated role list into an array.
function Split-Roles {
    param([string]$Value)
    return @($Value -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

$joiners = [System.Collections.Generic.List[object]]::new()
$movers = [System.Collections.Generic.List[object]]::new()
$leavers = [System.Collections.Generic.List[object]]::new()

foreach ($person in $hr) {
    $name = "$($person.FirstName) $($person.LastName)"
    $account = $accounts[$person.EmployeeId]
    $terminated = $person.Status -eq 'Terminated'

    if ($terminated) {
        # Leaver: only act if the account still exists and is enabled.
        if ($account -and $account.AccountEnabled -eq 'True') {
            $leavers.Add([pscustomobject]@{
                EmployeeId     = $person.EmployeeId
                Username       = $account.Username
                DisplayName    = $name
                LeaverType     = 'Terminated'
                EndDate        = $person.EndDate
                CurrentRoles   = $account.Roles
                Action         = 'Disable account and remove all roles'
            })
        }
        continue
    }

    if (-not $account) {
        # Joiner: provision a new account with the baseline RBAC roles.
        $username = "$($person.FirstName).$($person.LastName)".ToLowerInvariant()
        $joiners.Add([pscustomobject]@{
            EmployeeId   = $person.EmployeeId
            Username     = $username
            DisplayName  = $name
            Email        = $person.Email
            Department   = $person.Department
            JobTitle     = $person.JobTitle
            StartDate    = $person.StartDate
            RolesToGrant = (Get-ExpectedRoles $person) -join ';'
        })
        continue
    }

    # Mover: department or job title has changed since the directory was last updated.
    $changes = @()
    if ($person.Department -ne $account.Department) { $changes += "Department $($account.Department) -> $($person.Department)" }
    if ($person.JobTitle -ne $account.JobTitle) { $changes += "JobTitle '$($account.JobTitle)' -> '$($person.JobTitle)'" }

    if ($changes.Count) {
        $expected = Get-ExpectedRoles $person
        $current = Split-Roles $account.Roles
        $toAdd = @($expected | Where-Object { $_ -notin $current })
        $toRevoke = @($current | Where-Object { $_ -notin $expected })
        $movers.Add([pscustomobject]@{
            EmployeeId    = $person.EmployeeId
            Username      = $account.Username
            DisplayName   = $name
            Change        = $changes -join '; '
            RolesToAdd    = $toAdd -join ';'
            RolesToRevoke = $toRevoke -join ';'
        })
    }
}

# Orphaned accounts: enabled in the directory but not present in HR at all.
foreach ($account in $directory) {
    if ($account.EmployeeId -notin $hrIds -and $account.AccountEnabled -eq 'True') {
        $leavers.Add([pscustomobject]@{
            EmployeeId   = $account.EmployeeId
            Username     = $account.Username
            DisplayName  = $account.DisplayName
            LeaverType   = 'Orphaned (missing from HR)'
            EndDate      = ''
            CurrentRoles = $account.Roles
            Action       = 'Disable account pending HR confirmation'
        })
    }
}

$terminated = @($leavers | Where-Object LeaverType -eq 'Terminated')
$orphaned = @($leavers | Where-Object LeaverType -ne 'Terminated')
$outputFiles = 'joiners.csv', 'movers.csv', 'leavers.csv', 'jml-audit-summary.md', 'jml-audit-log.json'

# Dry run: report what would be written and stop without touching the disk.
if (-not $PSCmdlet.ShouldProcess($OutputDirectory, "Write $($outputFiles -join ', ')")) {
    Write-Host ''
    Write-Host "JML dry run as of $AsOfDate (WhatIf, no files written)"
    Write-Host ('-' * 50)
    Write-Host ("  Joiners                  {0,3}" -f $joiners.Count)
    Write-Host ("  Movers                   {0,3}" -f $movers.Count)
    Write-Host ("  Leavers (terminated)     {0,3}" -f $terminated.Count)
    Write-Host ("  Orphaned active accounts {0,3}" -f $orphaned.Count)
    Write-Host ''
    Write-Host 'Would write:'
    foreach ($file in $outputFiles) { Write-Host "  $(Join-Path $OutputDirectory $file)" }
    Write-Host ''
    return
}

# Write the CSV outputs, keeping a header row even when a list is empty.
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null

function Export-Result {
    param($Rows, [string]$Path, [string]$Header)
    if ($Rows.Count) { $Rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding utf8 }
    else { $Header | Set-Content -LiteralPath $Path -Encoding utf8 }
}

Export-Result $joiners (Join-Path $OutputDirectory 'joiners.csv') 'EmployeeId,Username,DisplayName,Email,Department,JobTitle,StartDate,RolesToGrant'
Export-Result $movers (Join-Path $OutputDirectory 'movers.csv') 'EmployeeId,Username,DisplayName,Change,RolesToAdd,RolesToRevoke'
Export-Result $leavers (Join-Path $OutputDirectory 'leavers.csv') 'EmployeeId,Username,DisplayName,LeaverType,EndDate,CurrentRoles,Action'

# Build the Markdown audit summary.
$unchanged = $hr.Count - $joiners.Count - $movers.Count - @($hr | Where-Object Status -eq 'Terminated').Count

$md = [System.Collections.Generic.List[string]]::new()
$md.Add('# JML Audit Summary')
$md.Add('')
$md.Add("Sync date: $AsOfDate. HR records: $($hr.Count). Directory accounts: $($directory.Count).")
$md.Add('')
$md.Add('| Category | Count |')
$md.Add('| --- | --- |')
$md.Add("| Joiners to provision | $($joiners.Count) |")
$md.Add("| Movers to update | $($movers.Count) |")
$md.Add("| Leavers to disable | $($terminated.Count) |")
$md.Add("| Orphaned active accounts | $($orphaned.Count) |")
$md.Add("| Unchanged active staff | $unchanged |")
$md.Add('')

$md.Add('## Joiners')
$md.Add('')
if ($joiners.Count) {
    $md.Add('| Employee | Name | Department | Job title | Start date | Roles to grant |')
    $md.Add('| --- | --- | --- | --- | --- | --- |')
    foreach ($x in $joiners) { $md.Add("| $($x.EmployeeId) | $($x.DisplayName) | $($x.Department) | $($x.JobTitle) | $($x.StartDate) | $($x.RolesToGrant -replace ';', ', ') |") }
} else { $md.Add('No joiners.') }
$md.Add('')

$md.Add('## Movers')
$md.Add('')
if ($movers.Count) {
    $md.Add('| Employee | Name | Change | Roles to add | Roles to revoke |')
    $md.Add('| --- | --- | --- | --- | --- |')
    foreach ($x in $movers) {
        $add = if ($x.RolesToAdd) { $x.RolesToAdd -replace ';', ', ' } else { 'None' }
        $revoke = if ($x.RolesToRevoke) { $x.RolesToRevoke -replace ';', ', ' } else { 'None' }
        $md.Add("| $($x.EmployeeId) | $($x.DisplayName) | $($x.Change) | $add | $revoke |")
    }
} else { $md.Add('No movers.') }
$md.Add('')

$md.Add('## Leavers and orphaned accounts')
$md.Add('')
if ($leavers.Count) {
    $md.Add('| Employee | Name | Type | End date | Action |')
    $md.Add('| --- | --- | --- | --- | --- |')
    foreach ($x in $leavers) {
        $end = if ($x.EndDate) { $x.EndDate } else { 'Not recorded' }
        $md.Add("| $($x.EmployeeId) | $($x.DisplayName) | $($x.LeaverType) | $end | $($x.Action) |")
    }
} else { $md.Add('No leavers or orphaned accounts.') }
$md.Add('')
$md.Add('All names and data in this report are fictional and belong to the sample company Taff Valley Services.')

$md | Set-Content -LiteralPath (Join-Path $OutputDirectory 'jml-audit-summary.md') -Encoding utf8

# Structured JSON audit log for downstream tools or an audit trail.
$auditLog = [ordered]@{
    SyncDate          = $AsOfDate
    GeneratedAt       = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    HrRecords         = $hr.Count
    DirectoryAccounts = $directory.Count
    Counts            = [ordered]@{
        Joiners  = $joiners.Count
        Movers   = $movers.Count
        Leavers  = $terminated.Count
        Orphans  = $orphaned.Count
    }
    Joiners           = @($joiners)
    Movers            = @($movers)
    Leavers           = @($terminated)
    Orphans           = @($orphaned)
}
$auditLog | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'jml-audit-log.json') -Encoding utf8

# Console summary.
Write-Host ''
Write-Host "JML sync as of $AsOfDate"
Write-Host ('-' * 50)
Write-Host ("  HR records               {0,3}" -f $hr.Count)
Write-Host ("  Directory accounts       {0,3}" -f $directory.Count)
Write-Host ("  Joiners                  {0,3}" -f $joiners.Count)
Write-Host ("  Movers                   {0,3}" -f $movers.Count)
Write-Host ("  Leavers (terminated)     {0,3}" -f $terminated.Count)
Write-Host ("  Orphaned active accounts {0,3}" -f $orphaned.Count)
Write-Host ''
Write-Host "Outputs written to $OutputDirectory"
Write-Host ''
