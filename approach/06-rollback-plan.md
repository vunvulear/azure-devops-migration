# Rollback Plan

## Key Fact: The Migration is Non-Destructive to the Source

The Data Migration Tool works from a **detached copy** of the collection. Your source database is not modified or deleted. This makes rollback straightforward.

---

## Rollback Scenario: Reattach the Collection

If the migration fails or the result is unsatisfactory:

1. **Reattach the collection** to Azure DevOps Server:
   - Azure DevOps Server Admin Console → Application Tier → Team Project Collections → **Attach Collection**
   - Or via CLI:
     ```powershell
     & "C:\Program Files\Azure DevOps Server 2022\Tools\TfsConfig.exe" collection /attach /collectionDb:"localhost\SQLEXPRESS;AzureDevOps_DefaultCollection"
     ```
     > Adjust the SQL instance and database name to match your environment. Server 2022 uses `AzureDevOps_` prefix; older versions use `Tfs_`.
2. **Start the collection**:
   ```powershell
   & "C:\Program Files\Azure DevOps Server 2022\Tools\TfsConfig.exe" collection /start /collectionName:DefaultCollection
   ```
3. **Verify** users can access the collection normally.
4. **Notify users** that migration was rolled back, on-prem is active again.

Your team is back to normal. No data is lost.

---

## Test Run Organizations

- Test run (dry run) organizations are **automatically deleted after 45 days**.
- You must delete previous test run organizations before running a new test run or production run.
- Deleting an org can take up to **1 hour** to release the name.

---

## Production Run Rollback

If a **production** migration completed but you discover issues:

1. **Do NOT decommission** the on-premises server yet.
2. Reattach the collection on-premises (same steps as above).
3. Investigate root cause using migration logs.
4. Contact [Azure DevOps Support](https://aka.ms/AzureDevOpsImportSupport) before re-running a production migration.
5. The cloud organization can be deleted (28-day soft-delete recovery period).

> **Important**: If you need to repeat a completed production migration, you **must** contact Microsoft support before queuing another one.

---

## Pre-Migration Safeguards (YOU Do This Before Migration)

### 1. Full SQL Backup
```sql
BACKUP DATABASE [AzureDevOps_DefaultCollection]
TO DISK = N'D:\Backups\AzureDevOps_DefaultCollection_PreMigration.bak'
WITH COMPRESSION, STATS = 10, CHECKSUM;
```
> Note: Database name may be `Tfs_DefaultCollection` on older server versions. Check in SSMS.

### 2. Verify the Backup
```sql
RESTORE VERIFYONLY
FROM DISK = N'D:\Backups\AzureDevOps_DefaultCollection_PreMigration.bak'
WITH CHECKSUM;
```

### 3. Run Pre-Cutover Checks Script

The `scripts/09-pre-cutover-checks.ps1` script automates baseline capture and pre-migration validation:
```powershell
powershell -ExecutionPolicy Bypass -File .\09-pre-cutover-checks.ps1
```
This saves a `pre-migration-baseline-<timestamp>.json` with project/repo/work item/build counts that `08-post-migration.ps1` uses for post-migration comparison.

See `execution/phase-3b-cutover-checklist.md` for the full cutover checklist.

### 4. Document Current State
Record before migration:
- [ ] Number of projects
- [ ] Number of work items per project
- [ ] Number of Git repositories
- [ ] Number of TFVC changesets
- [ ] Number of build/release definitions
- [ ] List of marketplace extensions installed
- [ ] List of service connections
- [ ] List of agent pools and agents
- [ ] User access levels

---

## Communication Templates

### Rollback Notification
```
Subject: Azure DevOps Migration — Rollback Notice

Team,

The planned migration from Azure DevOps Server to Azure DevOps Services has been
rolled back due to [REASON].

The on-premises Azure DevOps Server is active and available at:
  [ON-PREM URL]

All data remains intact. No data was lost.
We will investigate and communicate a new migration timeline.

Regards,
[Your Name]
```

### Successful Migration Notification
```
Subject: Azure DevOps Migration — Complete

Team,

The migration to Azure DevOps Services is complete.

Your new URL: https://dev.azure.com/[YOUR_ORG]

Action required:
1. Sign in with your organization email
2. Verify your projects are accessible
3. Update bookmarks and tool configurations
4. Report any issues to [CONTACT]

Notes:
- The on-premises server remains in read-only mode for [X] days
- Service connections and agent pools need reconfiguration

Regards,
[Your Name]
```
