# Phase 5: Production Migration

**Goal**: Execute the final, permanent migration from Azure DevOps Server to Azure DevOps Services.

**Prerequisite**: Phase 4 test run was successful. All issues resolved. Team is ready for downtime.

> **Before starting**: Ensure you have filled in inputs #11, #17, #22–24, #31–33 in [`human-inputs-checklist.md`](human-inputs-checklist.md). This is the point of no return.

---

## Before You Begin

### Confirm these are done:
- [ ] Successful test run completed and validated
- [ ] Test run organization **deleted** (required before production run)
- [ ] Maintenance window scheduled and communicated to all stakeholders
- [ ] SQL backup of the collection taken (see `approach/06-rollback-plan.md`)
- [ ] Rollback plan reviewed by the team

---

## What the TOOL Does

Exactly the same as the test run (Phase 4), but the resulting organization is **permanent**.

## What YOU Do

---

### Step 1: Detach the Collection (Again)

If you reattached the collection after the test run, you must **detach it again** for the production run.

> **This is the point of no return for your users.** The collection goes offline.

**Option A**: Admin Console → Team Project Collections → Detach Collection

**Option B** (command line):
```powershell
& "C:\Program Files\Azure DevOps Server 2022\Tools\TfsConfig.exe" collection /detach /collectionName:DefaultCollection
```

> **PowerShell note**: Use `&` operator to run the executable.

### Step 2: Generate Fresh DACPAC (If Using DACPAC Method)

Since data may have changed since the test run, generate a **new** DACPAC from the freshly detached database:

```cmd
SqlPackage.exe /sourceconnectionstring:"Data Source=localhost\SQLEXPRESS;Initial Catalog=AzureDevOps_DefaultCollection;Integrated Security=True" /targetFile:C:\DACPAC\AzureDevOps_DefaultCollection.dacpac /action:extract /p:ExtractAllTableData=true /p:IgnoreUserLoginMappings=true /p:IgnorePermissions=true /p:Storage=Memory
```

Or use the automation script: `powershell -ExecutionPolicy Bypass -File .\05-generate-dacpac.ps1 -SkipDetach`

If using SQL Azure VM method: restore the fresh backup to the VM instead.

> **Note**: Adjust `localhost\SQLEXPRESS` and `AzureDevOps_DefaultCollection` to match your environment. See Phase 3 for details.

### Step 3: Upload Fresh DACPAC

Upload the new DACPAC to your Azure Storage Container, replacing the old one.

> Use AzCopy for files > 10 GB.

### Step 4: Generate a New SAS Token (If Expired)

If the SAS token from Phase 3 expired, generate a new one:
- Read + List permissions only
- Expiry: ≤ 7 days
- Update the SAS token in `migration.json`

### Step 5: Update import.json for Production

Change **two** fields:

```json
"ImportType": "ProductionRun"
```

Also verify the **organization name** is what you want (without `-dryrun`).

> **SAS URL**: If you re-ran the upload script, verify `Source.Location` has the correct SAS URL format with the `?` separator: `https://<account>.blob.core.windows.net/<container>?sv=...`

If using the name reservation strategy from `approach/02-prerequisites.md`:
- Use a temporary name now (e.g., `yourcompany-import`)
- Rename after migration completes

### Step 6: Queue the Production Migration

```cmd
Migrator import /importFile:"C:\path\to\import.json"
```

Or use the automation script: `powershell -ExecutionPolicy Bypass -File .\07-run-import.ps1 -ImportType ProductionRun`

### Step 7: Sign In to Entra ID

Sign in with the same **Entra ID (AAD) account** used for test runs. This user becomes the **permanent organization owner**.

> **Reminder**: You MUST use an Entra ID account (e.g., `admin@yourtenant.onmicrosoft.com`), NOT a Microsoft Account (@outlook.com). See Phase 4 Step 5 for details.

### Step 8: Wait for Migration to Complete

- Email notification sent when started.
- Check status at `https://dev.azure.com/{org-name}` after 5-10 minutes.
- Email notification sent when complete.

### Step 9: Verify the Migration

Same validation as Phase 4 Step 6, but more thorough:

1. **All projects** present and accessible
2. **Source code** — repos, branches, history
3. **Work items** — data integrity, relationships, attachments
4. **Build history** — complete and matches source
5. **Area paths and iterations** — correct structure
6. **Permissions** — security groups, user access
7. **Teams** — membership and settings
8. **Dashboards and queries** — rendering correctly

---

## If Something Goes Wrong

### Migration failed to queue:
- Check error messages from the tool
- Verify `import.json` is correct
- Verify SAS token is valid and URL format includes `?` separator
- See [Troubleshooting](https://learn.microsoft.com/en-us/azure/devops/migrate/migration-troubleshooting)

### Migration queued but fails during import:
- Review the import log emails
- Common causes: DACPAC corruption, identity map issues, network timeout
- You can **reattach the collection on-premises** to restore service (see `approach/06-rollback-plan.md`)
- **Contact Microsoft support** at https://aka.ms/AzureDevOpsImportSupport before re-running a production migration

### Migration completed but data issues found:
- **Do NOT decommission** on-prem server yet
- Investigate with the migrated org as reference
- Contact support if needed

---

## After Successful Migration

Proceed immediately to **Phase 6: Post-Migration Tasks**.

> **Do NOT delete or decommission the on-premises server until Phase 6 is fully complete and the team has validated everything.**

---

## Summary: Tool vs You

| Action | Who |
|--------|-----|
| Parse and validate migration.json | **Tool** |
| Queue migration to Azure | **Tool** |
| Import data and create organization | **Microsoft's service** |
| Send email notifications | **Microsoft's service** |
| Delete test run organization | **You** |
| Detach collection (again if reattached) | **You** |
| Generate fresh DACPAC | **You** |
| Upload DACPAC to storage | **You** |
| Refresh SAS token if expired | **You** |
| Update import.json to ProductionRun | **You** |
| Run `Migrator import` command | **You** |
| Sign in to Entra ID | **You** |
| Validate migrated data thoroughly | **You** |
| Handle failures / contact support | **You** |

---

## Automation

- `scripts/07-run-import.ps1 -ImportType ProductionRun` — Automates the import command with safety confirmations
- `production/` folder — Provides a full 6-step orchestrated production migration (preflight → prepare → execute → validate → restore access levels → post-migration tasks)

See the main `README.md` for details.
