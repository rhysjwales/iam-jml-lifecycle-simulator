# IAM JML Lifecycle Simulator



> **Flagship hub:** Try the interactive cyber defence game, Identity Drill and offline Audit Workbench in [Agent Gate (interactive IAM & AI security hub)](https://rhysj.wales/tools/agent-gate/) on [rhysj.wales](https://rhysj.wales/tools/agent-gate/).

A small PowerShell 7 script that simulates a joiner, mover and leaver (JML) sync. It compares an HR snapshot with a directory export, uses a role-based access control (RBAC) matrix to work out who should have which roles, and reports the access changes that need to happen. It is a reporting tool only and never changes any account.

[Read the case study](https://rhysj.wales/tools/jml-lifecycle/case-study/) | [More of my work on rhysj.wales](https://rhysj.wales)

![Joiner, mover and leaver report showing sample data](docs/screenshot.png)

*Sample report rendered from the Markdown file included in this repository.*

All company, staff and email details in the sample data are fictional. The company is "Taff Valley Services" and every email uses the reserved `taffvalley.example` domain.

## Why it matters

People need the right access on their first day, and they shouldn't keep old access when they change jobs or leave. This script compares HR records with the directory to find those differences.

## What this project shows

PowerShell, joiner, mover and leaver processes, role-based access control, dry runs and audit logging.

## Quick start

Requires PowerShell 7.

```powershell
git clone https://github.com/rhysjwales/iam-jml-lifecycle-simulator.git
cd iam-jml-lifecycle-simulator
pwsh ./Invoke-JmlSync.ps1 -WhatIf
```

The included sample data is fictional. No real people, companies or access records are used in the samples.

## Files

```
Invoke-JmlSync.ps1           The script, with comment-based help and -WhatIf support
Test-JmlSync.ps1             Lightweight tests for dry-run and normal runs
data/
  hr-snapshot.csv            Sample HR snapshot (13 staff, including one leaver)
  current-directory.csv      Sample directory export with current roles
  rbac-role-matrix.json      Baseline, department and job title roles
output/
  joiners.csv                Sample result: new accounts and roles to provision
  movers.csv                 Sample result: roles to add and revoke after a change
  leavers.csv                Sample result: terminated staff and orphaned accounts
  jml-audit-summary.md       Sample result: readable audit summary
  jml-audit-log.json         Sample result: structured audit log with counts and changes
.gitignore
```

The sample outputs in `output/` are committed so you can see the results here on GitHub.

## How it decides

| Category | Rule | Output |
| --- | --- | --- |
| Joiner | In HR, not terminated, and no directory account with the same `EmployeeId` | Username, department, job title, start date and baseline roles to grant |
| Mover | In HR and the directory, but the department or job title is different | What changed, roles to add and roles to revoke so access matches the new role |
| Leaver | Marked `Terminated` in HR, and the directory account is still enabled | End date, current roles and the action to take |
| Orphaned | Enabled in the directory, but the `EmployeeId` is not in HR at all | Listed in `leavers.csv` and flagged for review |

Expected roles are the baseline roles for everyone, plus the roles for the person's department, plus any extra roles for their job title.

## RBAC matrix

```json
{
  "BaselineRoles": ["All-Staff"],
  "DepartmentRoles": { "FIN": ["Finance-Read"], "IT": ["ServiceDesk-Tickets"] },
  "JobTitleRoles": { "Systems Administrator": ["Server-Admin", "Identity-Admin"] }
}
```

Roles in the directory export are separated by semicolons, for example `All-Staff;Finance-Read;Finance-Reports`.

## Running it

Requires PowerShell 7 or later (`pwsh`).

```powershell
# Run the sample sync
pwsh ./Invoke-JmlSync.ps1

# Dry run: show the counts and the files that would be written, without writing anything
pwsh ./Invoke-JmlSync.ps1 -WhatIf

# Run the tests
pwsh ./Test-JmlSync.ps1

# Use your own files and a fixed sync date for the audit summary
pwsh ./Invoke-JmlSync.ps1 -HrSnapshot ./hr.csv -DirectoryExport ./directory.csv -AsOfDate 2026-12-18

# Show the built-in help
Get-Help ./Invoke-JmlSync.ps1 -Full
```

| Parameter | Default | Description |
| --- | --- | --- |
| `-HrSnapshot` | `data/hr-snapshot.csv` | HR snapshot to compare |
| `-DirectoryExport` | `data/current-directory.csv` | Current directory accounts and roles |
| `-RoleMatrix` | `data/rbac-role-matrix.json` | RBAC role matrix |
| `-OutputDirectory` | `output` | Folder for the output files |
| `-AsOfDate` | today | Date shown in the audit summary (`yyyy-MM-dd`) |

## Dry run with -WhatIf

The script supports `-WhatIf`. In dry-run mode it still reads the inputs and calculates every joiner, mover, leaver and orphan, prints the counts and lists the five files it would write, but it does not create the output folder or any files. This is handy for checking a new HR snapshot before producing the audit pack.

## JSON audit log

`jml-audit-log.json` records the sync date, a timestamp, the number of HR records and directory accounts, the counts, and arrays of joiners, movers, leavers and orphans. It gives other tools, or an audit trail, a structured copy of the same results.

## Tests

`Test-JmlSync.ps1` needs nothing beyond PowerShell 7. It runs the sync in `-WhatIf` mode and in normal mode against a temporary folder, checks that the dry run writes nothing, and asserts the exact expected counts (2 joiners, 1 mover, 1 leaver and 1 orphan) in both the CSV outputs and the JSON audit log. It prints `PASS` or `FAIL` for each check and returns exit code 1 if anything fails.

## Sample result

```
JML sync as of 2026-12-18
--------------------------------------------------
  HR records                13
  Directory accounts        13
  Joiners                    2
  Movers                     1
  Leavers (terminated)       1
  Orphaned active accounts   1
```

The full summary is in [`output/jml-audit-summary.md`](output/jml-audit-summary.md).

## Ideas for later

- Flag role drift, where a person's department and title are unchanged but their roles no longer match the matrix.
- Produce a changes file that can be imported into an identity platform for approval.
- Keep a dated copy of each run to show that lifecycle checks are carried out.
