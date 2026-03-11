# Production Migration Orchestration

This folder contains everything needed to execute the **final production migration** from Azure DevOps Server to Azure DevOps Services. Run these scripts **only after** a successful dry run.

## Prerequisites

Before starting production migration:

- [ ] `scripts/migration-config.json` is fully configured
- [ ] Scripts 00→06 have been run (prerequisites, users, validate, prepare, DACPAC, storage)
- [ ] **Dry run completed and validated** (`dry-run/` folder)
- [ ] **Dry-run organization deleted** (run `dry-run/05-cleanup-dry-run.ps1`)
- [ ] Maintenance window scheduled and communicated to all stakeholders
- [ ] SQL backup of collection database taken
- [ ] Rollback plan reviewed (`approach/06-rollback-plan.md`)
- [ ] On-prem access level export and `access-levels.csv` prepared
- [ ] Service connections, secrets, extensions, agent pools documented

## Scripts — Run in Order

| Step | Script | What It Does | Interactive? |
|------|--------|-------------|-------------|
| 1 | `01-preflight-check.ps1` | Validates everything + confirms dry run passed, test org deleted, SQL backup exists | No |
| 2 | `02-prepare-production.ps1` | Detaches collection, generates fresh DACPAC, uploads to Azure Storage, refreshes SAS, sets ImportType=ProductionRun | **Yes** (detach confirmation) |
| 3 | `03-execute-production.ps1` | Runs `Migrator import` (ProductionRun) with multi-layer safety gates, polls until org is live | **Yes** (Entra ID sign-in [must be AAD, not MSA] + PRODUCTION confirmation) |
| 4 | `04-validate-production.ps1` | Deep validation: projects, repos, work items, builds, users — compared against on-prem and dry-run | No (needs PAT) |
| 5 | `05-restore-access-levels.ps1` | Bulk-restores access levels from the on-prem export CSV using az CLI | No (needs PAT) |
| 6 | `06-post-migration-tasks.ps1` | Interactive checklist guiding all manual post-migration work (billing, agents, connections, secrets, notify) | **Yes** (guided prompts) |

## Quick Start

```powershell
# Ensure dry-run is done and test org is deleted!
cd production
.\01-preflight-check.ps1          # Verify readiness
.\02-prepare-production.ps1       # Detach + fresh DACPAC + upload + SAS
.\03-execute-production.ps1       # Run the migration
.\04-validate-production.ps1      # Validate the result
.\05-restore-access-levels.ps1    # Restore user licenses
.\06-post-migration-tasks.ps1     # Guided manual steps
```

## Outputs

All production outputs are saved to a timestamped subfolder:
```
C:\MigrationExports\production-YYYYMMDD-HHmmss\
├── production-config.json        # Config snapshot at migration time
├── import-production.json        # The import.json used
├── preflight-report.txt          # Preflight check results
├── validation-report.txt         # Post-import validation results
├── access-level-changes.csv      # Access level corrections applied
├── cloud-projects.csv            # Projects in migrated org
├── cloud-users.csv               # Users and access levels
├── post-migration-checklist.txt  # Checklist with completion status
└── production-summary.txt        # Final migration summary
```

## CRITICAL: This Is Permanent

- **There is no undo** for a production migration (without Microsoft Support).
- The collection will remain **detached** on-premises during and after migration.
- You can **reattach** the collection on-prem as a rollback if the import fails (see `approach/06-rollback-plan.md`).
- Once validated, plan on-prem decommission after a 2–4 week parallel operation period.

## Important Notes (from actual migration experience)

- **Collection must be DETACHED** before DACPAC generation. A DACPAC from an attached collection is rejected (VS403250).
- **You must sign in with an Entra ID account** (e.g., `admin@yourtenant.onmicrosoft.com`), NOT a Microsoft Account (@outlook.com). MSA accounts fail with VS403251.
- **IE Enhanced Security Configuration** must be disabled on Windows Server, or the Migrator's auth window will fail with SP324081.
- **SAS URL in import.json** must be a full URL with `?` separator: `https://<account>.blob.core.windows.net/<container>?sv=...`
- The Migrator generates `import.json` (not `migration.json`).
- **Azure DevOps Server 2022** uses `AzureDevOps_` database prefix (not `Tfs_`) and URL format `http://localhost/DefaultCollection` (no `/tfs`, no `:8080`).
- Use `Connect-AzAccount -TenantId "<your-tenant-id>"` when MFA is enabled on multiple tenants.
- Use `& $exe $args` in PowerShell (not `@args` splatting) when calling external executables.
