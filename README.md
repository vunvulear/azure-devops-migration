# Azure DevOps Server → Azure DevOps Services Migration

Migration from Azure DevOps Server (on-premises) to Azure DevOps Services (cloud) using the official **Azure DevOps Data Migration Tool** from Microsoft.

- **Tool**: [Azure DevOps Data Migration Tool](https://www.microsoft.com/en-us/download/details.aspx?id=54274)
- **Documentation**: [Microsoft Migration Docs](https://learn.microsoft.com/azure/devops/migrate/migration-overview)
- **Supported versions**: Azure DevOps Server 2022.1 or 2022.2
- **Supported OS**: Windows Server 2019, Windows Server 2022, Windows Server 2025

---

## Folder Structure

```
AzureDevOpsMigration/
├── README.md                  # This file
├── migration-secrets.json     # 🔒 ALL secrets, credentials, connection strings (gitignored)
├── .gitignore                 # Excludes secrets, state files, DACPAC from source control
├── approach/                  # WHY and WHAT — migration strategy, planning, constraints
│   ├── 01-overview.md         # High-level approach, what the tool does, limitations
│   ├── 02-prerequisites.md    # Everything that must be in place before starting
│   ├── 03-data-scope.md       # What data gets migrated and what doesn't
│   ├── 04-identity-mapping.md # How identity mapping works (AD → Entra ID)
│   ├── 05-sizing-strategy.md  # DACPAC vs SQL Azure VM method, size limits
│   └── 06-rollback-plan.md    # What to do if things go wrong
│
├── execution/                 # HOW — step-by-step execution, clearly split between
│   │                          #   what the TOOL does vs what YOU do manually
│   ├── human-inputs-checklist.md  # ⬅ START HERE — all values/decisions you need to prepare
│   ├── phase-1-validate.md        # Validate the collection
│   ├── phase-2-prepare.md         # Generate migration files (prepare command)
│   ├── phase-3-prepare-infra.md   # Manual infra steps: detach, DACPAC, storage, SAS
│   ├── phase-3b-cutover-checklist.md # Pre & post cutover checks (automated + manual)
│   ├── phase-4-test-run.md        # Run a test (dry-run) migration
│   ├── phase-5-production-run.md  # Run the final production migration
│   └── phase-6-post-migration.md  # Post-migration manual tasks
│
├── scripts/                   # PowerShell automation scripts — run in order
│   ├── migration-config.json      # ⬅ CONFIGURE FIRST — all settings in one file
│   ├── 00-collect-inputs.ps1      # Validate prerequisites, SQL, tools, connectivity
│   ├── 01-export-users-and-access-levels.ps1  # Export on-prem users + access levels
│   ├── 02-ensure-entra-users.ps1  # Cross-ref with Entra ID, create missing users
│   ├── 03-run-validate.ps1        # Run Migrator validate
│   ├── 04-run-prepare.ps1         # Run Migrator prepare (generates import.json)
│   ├── 05-generate-dacpac.ps1     # Detach collection + generate DACPAC
│   ├── 06-upload-to-azure-storage.ps1  # Create storage, upload, generate SAS token
│   ├── 07-run-import.ps1          # Run Migrator import (DryRun or ProductionRun)
│   ├── 08-post-migration.ps1      # Validate cloud org + restore access levels
│   └── 09-pre-cutover-checks.ps1  # Pre-migration validation + baseline snapshot
│
├── dry-run/                   # Orchestrated test migration — run as a sequence
│   ├── README.md                  # Dry-run documentation and outputs guide
│   ├── 01-preflight-check.ps1     # Validates all prerequisites for the dry run
│   ├── 02-prepare-dry-run.ps1     # Copies migration.json, sets ImportType=DryRun
│   ├── 03-execute-dry-run.ps1     # Runs import + polls until test org is available
│   ├── 04-validate-dry-run.ps1    # Validates projects/repos/work items/users in test org
│   └── 05-cleanup-dry-run.ps1     # Deletes test org (required before production)
│
└── production/                # Orchestrated production migration — the real thing
    ├── README.md                  # Production migration documentation
    ├── 01-preflight-check.ps1     # Validates everything + dry-run passed + human confirmations
    ├── 02-prepare-production.ps1  # Detach, fresh DACPAC, upload, SAS, set ProductionRun
    ├── 03-execute-production.ps1  # Multi-safety-gate import + polls until org is live
    ├── 04-validate-production.ps1 # Deep validation: projects, repos, work items, builds, users
    ├── 05-restore-access-levels.ps1  # Bulk-restores access levels from on-prem export
    └── 06-post-migration-tasks.ps1   # Interactive guided checklist (14 manual tasks)
```

## Quick Start

1. Read `approach/` to understand the strategy, constraints, and prerequisites.
2. **Fill in `execution/human-inputs-checklist.md`** — this lists every value, decision, and credential you need to prepare before starting. Do not skip this.
3. **Fill in `migration-secrets.json`** — enter all secrets, credentials, and connection strings (see below).
4. **Edit `scripts/migration-config.json`** with your environment values, then run scripts 00→08 in order.
5. Follow `execution/` phases 1→6 for detailed manual guidance alongside the scripts.

## Secrets & Credentials (`migration-secrets.json`)

All sensitive connection information is stored in **one file** at the root: `migration-secrets.json`. This file is **gitignored** and must never be committed.

| Section | What It Contains |
|---------|-----------------|
| `source` | On-prem Azure DevOps Server URL, SQL Server instance, database names, SQL auth credentials |
| `destination` | Entra ID tenant, org name, region, owner PAT, Azure subscription, storage account, SAS token |
| `sqlAzureVm` | SQL Azure VM credentials (only if collection > 150 GB) |
| `entraId` | Entra ID sign-in account, Graph API app registration (for automated user management) |
| `azureCli` | Service principal for Az PowerShell / CLI authentication |
| `tool` | Local paths to Migrator.exe, SqlPackage.exe, TfsConfig.exe |
| `paths` | DACPAC output, export directory, migration.json path, SQL backup path |

> **Security**: This file contains PATs, passwords, and connection strings. Treat it like a credential vault. The `.gitignore` ensures it won't be committed. Back it up securely if needed.

## Scripts Overview

All scripts read from a single `scripts/migration-config.json` configuration file. Fill it in once, and every script uses it.

| Script | Phase | What It Does |
|--------|-------|-------------|
| `00-collect-inputs.ps1` | Pre | Validates SQL connectivity, tool paths, TFSEXECROLE, disk space, region |
| `01-export-users-and-access-levels.ps1` | Pre | Exports all users, group memberships, and access levels from on-prem |
| `02-ensure-entra-users.ps1` | Pre | Cross-references on-prem users with Entra ID; optionally creates missing users |
| `03-run-validate.ps1` | 1 | Runs `Migrator validate` with your configured parameters |
| `04-run-prepare.ps1` | 2 | Runs `Migrator prepare`, analyzes the identity map, saves import.json path |
| `05-generate-dacpac.ps1` | 3 | Optionally detaches collection, generates DACPAC via SqlPackage.exe |
| `06-upload-to-azure-storage.ps1` | 3 | Creates Azure Storage, uploads DACPAC + identity map, generates SAS token |
| `07-run-import.ps1` | 4/5 | Runs `Migrator import` for DryRun or ProductionRun |
| `08-post-migration.ps1` | 6 | Validates cloud org, compares access levels, bulk-updates from CSV |
| `09-pre-cutover-checks.ps1` | 3b | Pre-migration validation: baseline snapshot, SAS expiry, IE ESC, SQL backup, connectivity |

### Prerequisites for Scripts

```powershell
# Microsoft Graph (for Entra ID user management — script 02)
Install-Module Microsoft.Graph.Authentication -Scope CurrentUser
Install-Module Microsoft.Graph.Users -Scope CurrentUser
Install-Module Microsoft.Graph.Identity.SignIns -Scope CurrentUser

# Azure PowerShell (for storage account management — script 06)
Install-Module Az.Accounts -Scope CurrentUser
Install-Module Az.Storage -Scope CurrentUser
Install-Module Az.Resources -Scope CurrentUser

# Azure DevOps CLI (for access level bulk update — script 08)
az extension add --name azure-devops
```

## Dry-Run Orchestration

The `dry-run/` folder provides a **5-step orchestrated test migration** that chains together the individual scripts into a single end-to-end flow. Run this **after** scripts 00→06 are complete.

```powershell
cd dry-run
.\01-preflight-check.ps1       # Validates everything is ready
.\02-prepare-dry-run.ps1       # Sets ImportType=DryRun, validates migration.json
.\03-execute-dry-run.ps1       # Runs Migrator import, polls until org is live
.\04-validate-dry-run.ps1      # Checks projects, repos, work items, users
.\05-cleanup-dry-run.ps1       # Deletes test org (required before production)
```

| Step | Script | Interactive? |
|------|--------|-------------|
| Preflight | `01-preflight-check.ps1` | No |
| Prepare | `02-prepare-dry-run.ps1` | No |
| Execute | `03-execute-dry-run.ps1` | **Yes** — Entra ID sign-in window |
| Validate | `04-validate-dry-run.ps1` | No (needs PAT) |
| Cleanup | `05-cleanup-dry-run.ps1` | **Yes** — confirm org deletion |

All outputs go to a timestamped folder under the export path (e.g., `C:\MigrationExports\dry-run-20260302-140000\`). A shared `.dry-run-state.json` file tracks progress between scripts so each step knows the results of the previous one.

See `dry-run/README.md` for full details.

## Production Migration Orchestration

The `production/` folder provides a **6-step orchestrated production migration**. Run this **only after** a successful dry run.

```powershell
cd production
.\01-preflight-check.ps1          # Validates everything + human confirmations
.\02-prepare-production.ps1       # Detach + fresh DACPAC + upload + SAS + set ProductionRun
.\03-execute-production.ps1       # Multi-safety-gate import + polls until org is live
.\04-validate-production.ps1      # Deep validation of migrated org
.\05-restore-access-levels.ps1    # Bulk-restore access levels from on-prem export
.\06-post-migration-tasks.ps1     # Interactive guided checklist (14 manual tasks)
```

| Step | Script | Interactive? |
|------|--------|-------------|
| Preflight | `01-preflight-check.ps1` | **Yes** — 5 human confirmations (maintenance, backup, notification, etc.) |
| Prepare | `02-prepare-production.ps1` | **Yes** — type `DETACH` to confirm collection detach |
| Execute | `03-execute-production.ps1` | **Yes** — type `PRODUCTION` + org name to confirm, then Entra ID sign-in |
| Validate | `04-validate-production.ps1` | No (needs PAT) |
| Access Levels | `05-restore-access-levels.ps1` | No (needs PAT, supports `-WhatIf`) |
| Post-Migration | `06-post-migration-tasks.ps1` | **Yes** — guided walk-through of 14 tasks, pausable/resumable |

Key differences from dry-run:
- **Triple safety gate** on import: typed `PRODUCTION` + typed org name + Entra ID sign-in
- **Detach + fresh DACPAC + upload** all in one script (02)
- **Access level bulk restore** as a dedicated script (05)
- **14-task guided checklist** (06) that saves progress and can be paused/resumed

See `production/README.md` for full details.

## Lessons Learned (from actual migration)

The following issues were encountered and resolved during a real migration from Azure DevOps Server 2022.2 to Azure DevOps Services. Review these before starting your migration.

### Critical Findings

| Issue | Details | Resolution |
|-------|---------|------------|
| **Entra ID account required** | `Migrator import` requires a Microsoft Entra ID (AAD) account. Microsoft Accounts (MSA, e.g. `@outlook.com`) are rejected with error VS403251. | Create an Entra ID user (e.g. `admin@yourtenant.onmicrosoft.com`) and assign it Owner on the Azure subscription. Use this account for the import sign-in. |
| **Collection MUST be detached** | The DACPAC is rejected (VS403250) if generated from an attached collection, even for dry-run. | Always detach the collection with `TfsConfig collection /detach /collectionName:<name>` before generating the DACPAC. |
| **Migrator generates import.json, not migration.json** | The `prepare` command outputs `import.json` in its log folder, not `migration.json` as some docs suggest. | Scripts and docs updated to look for both filenames. |
| **IE Enhanced Security Configuration** | On Windows Server, the Migrator's Entra ID authentication window fails with SP324081 (JavaScript/cookies blocked) due to IE ESC. | Disable IE ESC via registry — see Troubleshooting section below. |
| **SAS URL format** | `Source.Location` in import.json must be a full URL with `?` separator: `https://<account>.blob.core.windows.net/<container>?sv=...`. Missing `?` causes VS403247. | Ensure SAS token includes the `?` prefix when building the URL. |
| **Tenant ID required for MFA** | `Connect-AzAccount` fails when account has access to multiple tenants with MFA. Must specify `-TenantId` explicitly. | Add `tenantId` to `migration-config.json` and pass to `Connect-AzAccount -TenantId`. |

### Script Compatibility Fixes

| Issue | Resolution |
|-------|------------|
| `Set-StrictMode -Version Latest` causes false errors | Removed from all scripts. Variable assignments can be treated as read-before-write in some contexts. |
| `@cmdArgs` splatting fails with external executables | Changed to `& $exe $cmdArgs` (dollar sign, not at-sign). PowerShell splatting is for cmdlets, not external EXEs. |
| `$PSScriptRoot` is empty when using `powershell -File` | Added fallback: `if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }`. |
| Azure DevOps Server 2022 URL format | No `/tfs` prefix, no port 8080. Just `http://localhost/DefaultCollection`. |
| Database names | Azure DevOps Server 2022 uses `AzureDevOps_` prefix (not `Tfs_`). Check with SSMS. |
| SQL table schema changes | `tbl_Identity` does not exist in Server 2022. User export script uses REST API instead of SQL queries. |

## Troubleshooting

Common errors encountered during migration and their solutions:

| Error Code | Message | Cause | Fix |
|-----------|---------|-------|-----|
| **VS403247** | Unable to access the package location | SAS URL malformed (missing `?` between container and token) | Verify `Source.Location` in import.json is `https://<account>.blob.core.windows.net/<container>?sv=...` |
| **VS403250** | DACPAC is not a detached collection database | DACPAC was generated from an attached (online) collection | Detach collection first: `& TfsConfig collection /detach /collectionName:<name>`, then regenerate DACPAC |
| **VS403251** | Identity cannot be used — it's a Microsoft Account | Signed in with an MSA (@outlook.com, @hotmail.com) instead of Entra ID | Create an Entra ID user in your tenant, assign Owner on subscription, use that account for import sign-in |
| **SP324081** | Check IE security settings for JavaScript and cookies | IE Enhanced Security Configuration blocks Migrator's auth window | Disable IE ESC: `Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A7-37EF-4b3f-8CFC-4F3A74704073}" -Name "IsInstalled" -Value 0` (repeat for `{A509B1A8-...}` for users). Also enable JavaScript in IE zones: `REG ADD "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\3" /v 1400 /t REG_DWORD /d 0 /f` |
| **Connect-AzAccount fails** | Account does not have access to subscription | MFA required on specific tenant, but default login tries all tenants | Use `Connect-AzAccount -TenantId "<your-tenant-id>"` and select subscription by number |
| **$PSScriptRoot empty** | Join-Path cannot bind empty string | Running script with `powershell -File` from a different directory | Use fallback: `$(if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path })` |
