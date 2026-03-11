# Phase 3b: Cutover Checklist (Pre & Post Migration)

**Goal**: Systematic checklist of everything to verify before and after the migration cutover. Combines automated checks (scripts) with manual verification steps.

> This phase runs **between** Phase 3 (infrastructure) and Phase 4/5 (import). It ensures nothing is missed.

---

## Pre-Cutover Checks (BEFORE detaching the collection)

Run these checks while the collection is still online and accessible.

### Automated (Script)

Run `scripts/09-pre-cutover-checks.ps1` which automatically validates:

```powershell
powershell -ExecutionPolicy Bypass -File .\09-pre-cutover-checks.ps1
```

| Check | What It Validates | Blocking? |
|-------|------------------|-----------|
| Server connectivity | Azure DevOps Server is reachable, projects queryable | **Yes** |
| Baseline snapshot | Captures project/repo/work item/build counts per project, saves to JSON | **Yes** |
| Migrator tool | Migrator.exe exists at configured path | **Yes** |
| import.json | File exists, org name set, ImportType set, SAS URL format valid | **Yes** |
| SAS token expiry | Checks expiry date in SAS URL, warns if < 1 day | **Yes** |
| DACPAC file | DACPAC exists and is not stale (warns if > 48 hours old) | **Yes** |
| IdentityMapLog.csv | File exists in export or Migrator directory | **Yes** |
| SQL backup | Queries backup history, warns if no recent backup | **Yes** |
| IE ESC | Checks registry for IE Enhanced Security Configuration disabled | **Yes** |
| JavaScript zones | Checks IE Internet zone settings for JavaScript enabled | Warn |
| Disk space | Checks free space on DACPAC output drive | Warn |
| Internet connectivity | Tests dev.azure.com and login.microsoftonline.com reachability | **Yes** |
| Azure Storage | Tests SAS URL is accessible (read permission) | **Yes** |

The script saves a **pre-migration-baseline.json** to the export directory. This baseline is used by `08-post-migration.ps1` to compare cloud vs. on-prem counts after migration.

### Manual Checks

Complete these **before** starting the detach:

- [ ] **Fresh SQL backup taken** — Verify by checking the backup file exists and is recent:
  ```sql
  BACKUP DATABASE [AzureDevOps_DefaultCollection]
  TO DISK = N'D:\Backups\AzureDevOps_DefaultCollection_PreMigration.bak'
  WITH COMPRESSION, STATS = 10, CHECKSUM;
  ```
- [ ] **Maintenance window active** — Team notified, no active work on the server
- [ ] **Entra ID account ready** — You have the Entra ID account credentials (NOT an MSA/@outlook.com account)
- [ ] **All users verified in Entra ID** — IdentityMapLog.csv reviewed, no unintended Historical entries
- [ ] **import.json reviewed** — Organization name, ImportType, SAS URL all correct
- [ ] **Rollback plan documented** — Team knows how to reattach collection if needed
- [ ] **Communication plan ready** — Draft emails for success and rollback scenarios (see `approach/06-rollback-plan.md`)

---

## Cutover Execution Order

After pre-cutover checks pass, execute in this exact order:

| Step | Action | Script/Manual | Duration |
|------|--------|--------------|----------|
| 1 | Take fresh SQL backup | Manual (SQL) | 5-30 min |
| 2 | Notify team: maintenance started | Manual (email) | 1 min |
| 3 | Detach collection | `TfsConfig collection /detach` | 2-5 min |
| 4 | Generate fresh DACPAC | `05-generate-dacpac.ps1 -SkipDetach` | 5-30 min |
| 5 | Upload to Azure Storage | `06-upload-to-azure-storage.ps1` | 2-15 min |
| 6 | Fix SAS URL if needed | Manual (PowerShell one-liner) | 1 min |
| 7 | Run import | `07-run-import.ps1` | 2-5 min |
| 8 | Wait for migration | (server-side) | 5-60 min |
| 9 | Post-migration validation | `08-post-migration.ps1` | 5-10 min |
| 10 | Notify team: migration complete | Manual (email) | 1 min |

> **Estimated total**: 30-120 minutes depending on collection size.

---

## Post-Cutover Checks (AFTER migration completes)

### Automated (Script)

Run `scripts/08-post-migration.ps1` which validates the new cloud organization:

```powershell
powershell -ExecutionPolicy Bypass -File .\08-post-migration.ps1
```

| Check | What It Validates |
|-------|------------------|
| Org connectivity | Can connect to new org via REST API |
| Project count | Matches pre-migration baseline |
| Repositories | Sample check across first 3 projects |
| Work items | Sample WIQL query per project |
| Build definitions | Count per project |
| User entitlements | Lists all users and access levels |
| Access level comparison | Compares cloud levels against on-prem export |
| Validation report | Generates comprehensive report file |

### Manual Checks (Immediate — within 1 hour)

- [ ] **Sign in to org** — Navigate to `https://dev.azure.com/<orgname>`, verify login works
- [ ] **Projects visible** — All projects appear in the org
- [ ] **Source code** — Browse at least one repo per project, verify history
- [ ] **Work items** — Open sample work items, check attachments and links
- [ ] **Build definitions** — Pipeline definitions are present (agents need reconnection)
- [ ] **Identity check** — Verify org owner is the Entra ID account used during import
- [ ] **Access levels** — Spot-check a few users in Organization Settings > Users

### Manual Checks (Within 24 hours)

- [ ] **Set up billing** — Organization Settings > Billing > Link Azure subscription
- [ ] **Reconfigure build agents** — Reconnect self-hosted agents, create new pools
- [ ] **Recreate service connections** — Per project, recreate Azure/GitHub/Docker connections
- [ ] **Re-enter variable group secrets** — Per project, Pipelines > Library > re-enter encrypted values
- [ ] **Reinstall marketplace extensions** — Organization Settings > Extensions > Browse Marketplace
- [ ] **Update Git remotes** — Developers run: `git remote set-url origin https://dev.azure.com/<org>/<project>/_git/<repo>`
- [ ] **Fix GitHub connections** — Update webhook URLs if applicable
- [ ] **Remap TFVC workspaces** — If using TFVC with local workspaces

### Manual Checks (Within 1 week)

- [ ] **All users signed in** — Users may not appear until first sign-in
- [ ] **Access levels corrected** — Run `08-post-migration.ps1 -ApplyAccessLevels` if needed
- [ ] **CI/CD pipelines tested** — Run at least one build per project to verify end-to-end
- [ ] **External integrations updated** — Webhooks, APIs, Slack/Teams notifications
- [ ] **Dashboards verified** — Check rendering and data in dashboards

### Manual Checks (Within 1 month)

- [ ] **VS subscribers verified** — Visual Studio subscribers should auto-detect on first sign-in
- [ ] **Billing confirmed** — Correct license counts purchased before end of grace period
- [ ] **On-prem decommission planned** — After 2-4 weeks of parallel operation
- [ ] **Final on-prem backup archived** — Take one last backup before decommissioning

---

## Rollback Decision

If critical issues are found post-migration:

| Severity | Action |
|----------|--------|
| **Data missing/corrupt** | Contact Microsoft Support. Do NOT re-run production import without their guidance. |
| **Users can't sign in** | Check Entra ID mapping, may just need first sign-in. |
| **Import failed** | Reattach collection: `& TfsConfig collection /attach /collectionDb:"localhost\SQLEXPRESS;AzureDevOps_DefaultCollection"` |
| **Minor issues** | Document and fix in the cloud org. Do not roll back for non-blocking issues. |

> **Key principle**: Rollback is reattaching the collection. Your on-prem data is untouched. See `approach/06-rollback-plan.md`.

---

## Automation

- `scripts/09-pre-cutover-checks.ps1` — Automated pre-migration validation and baseline capture
- `scripts/08-post-migration.ps1` — Automated post-migration validation and access level restore
- Pre-migration baseline is saved as `pre-migration-baseline-<timestamp>.json` and automatically used by post-migration script for comparison
