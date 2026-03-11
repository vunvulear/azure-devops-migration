# Dry-Run Orchestration

This folder contains everything needed to execute a **complete test migration (dry run)** from start to finish.

## Purpose

A dry run lets you validate the entire migration pipeline before committing to a production migration:
- Confirms DACPAC, identity map, and migration spec are correct
- Shows exactly how the migrated organization will look
- Catches data issues before they become permanent
- Test orgs are **free** and **auto-deleted after 45 days**

## Scripts — Run in Order

| Step | Script | What It Does | Interactive? |
|------|--------|-------------|-------------|
| 1 | `01-preflight-check.ps1` | Validates all prerequisites are met for a dry run | No |
| 2 | `02-prepare-dry-run.ps1` | Copies import.json, sets ImportType=DryRun, ensures SAS token is valid | No |
| 3 | `03-execute-dry-run.ps1` | Runs `Migrator import` with DryRun and polls until the org is available | **Yes** (Entra ID sign-in — must use AAD account, not MSA) |
| 4 | `04-validate-dry-run.ps1` | Connects to the test org, validates projects/repos/work items/users, generates report | No (needs PAT) |
| 5 | `05-cleanup-dry-run.ps1` | Guides you through deleting the test org (required before production or next test run) | **Yes** (manual confirmation) |

## Quick Start

```powershell
# 1. Ensure scripts/migration-config.json is fully configured
# 2. Ensure scripts 00-06 have been run (prerequisites, users, validate, prepare, DACPAC, storage)

# Run the full dry-run sequence:
cd dry-run
.\01-preflight-check.ps1
.\02-prepare-dry-run.ps1
.\03-execute-dry-run.ps1
.\04-validate-dry-run.ps1

# After reviewing the validation report:
.\05-cleanup-dry-run.ps1
```

## Outputs

All dry-run outputs are saved to a timestamped subfolder under the configured export path:
```
C:\MigrationExports\dry-run-YYYYMMDD-HHmmss\
├── dry-run-config.json          # Snapshot of config used for this run
├── import-dryrun.json           # The import.json used (with DryRun type)
├── preflight-report.txt         # Preflight check results
├── validation-report.txt        # Post-import validation results
├── cloud-projects.csv           # Projects found in test org
├── cloud-users.csv              # Users and access levels in test org
└── dry-run-summary.txt          # Overall pass/fail summary
```

## Re-Running a Dry Run

1. Run `05-cleanup-dry-run.ps1` to delete the previous test org (wait up to 1 hour for name release).
2. If data changed on-prem, re-run `scripts/05-generate-dacpac.ps1` and `scripts/06-upload-to-azure-storage.ps1`.
3. Re-run steps 1→4 above.

## Important Notes (from actual migration experience)

- **Collection must be DETACHED** before DACPAC generation. A DACPAC from an attached collection is rejected (VS403250).
- **You must sign in with an Entra ID account** (e.g., `admin@yourtenant.onmicrosoft.com`), NOT a Microsoft Account (@outlook.com). MSA accounts fail with VS403251.
- **IE Enhanced Security Configuration** must be disabled on Windows Server, or the Migrator's auth window will fail with SP324081.
- **SAS URL in import.json** must include the `?` separator between the container path and SAS parameters.
- The Migrator generates `import.json` (not `migration.json`).
