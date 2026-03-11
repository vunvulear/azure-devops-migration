# Phase 4: Test Run (Dry Run) Migration

**Goal**: Execute a test migration to validate that everything works before committing to a production migration.

**Prerequisite**: Phase 3 completed. `migration.json` fully configured with `ImportType: DryRun`.

> **Before starting**: Ensure you have filled in inputs #17, #21 in [`human-inputs-checklist.md`](human-inputs-checklist.md). The sign-in account becomes the org owner.

---

## Why Do a Test Run?

- Validates that your DACPAC/SQL VM, identity map, and migration spec are correct.
- Lets you see exactly how the migrated organization looks.
- Catches unique data shapes or issues that could fail a production run.
- Test run orgs are **free** (no license cost) and auto-deleted after **45 days**.

> **Microsoft strongly recommends** completing a test run before any production migration.

---

## What the TOOL Does

- Parses and validates `migration.json`.
- Queues the migration to Azure DevOps Services.
- **Microsoft's backend service** creates the new organization and imports the data.
- Sends email notifications when migration starts and completes.

## What YOU Do

---

### Step 1: Ensure ImportType is DryRun

Open `import.json` and confirm:
```json
"ImportType": "DryRun"
```

> Test run orgs automatically get `-dryrun` appended to the name. You can rename after.

### Step 2: Delete Previous Test Runs (If Any)

If you've done a test run before, you **must** delete the previous test run organization first:
- Go to: `https://dev.azure.com/{previous-org-name}` → Organization Settings → Overview → **Delete**
- Wait up to **1 hour** for the name to become available.

### Step 3: Disable IE Enhanced Security Configuration (Windows Server)

On Windows Server, the Migrator's Entra ID authentication window may fail with error **SP324081** (JavaScript/cookies blocked). Fix this before running import:

```powershell
# Disable IE ESC for Admins
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A7-37EF-4b3f-8CFC-4F3A74704073}" -Name "IsInstalled" -Value 0
# Disable IE ESC for Users
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A8-37EF-4b3f-8CFC-4F3A74704073}" -Name "IsInstalled" -Value 0
# Enable JavaScript in Internet zone
REG ADD "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\3" /v 1400 /t REG_DWORD /d 0 /f
REG ADD "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\3" /v 1A10 /t REG_DWORD /d 0 /f
```

### Step 4: Queue the Migration

```cmd
Migrator import /importFile:"C:\path\to\import.json"
```

Replace the path with the actual location of your `import.json` (found in the Migrator's log directory, e.g., `Logs\DefaultCollection\<timestamp>\import.json`).

### Step 5: Sign In to Entra ID

When prompted, sign in with an **Entra ID (AAD) account** from the same tenant used in Phase 2.

> **Critical**: You MUST use a **Microsoft Entra ID account** (e.g., `admin@yourtenant.onmicrosoft.com`), NOT a Microsoft Account (e.g., `@outlook.com`, `@hotmail.com`). Microsoft Accounts are rejected with error **VS403251**.

> **This user becomes the organization owner.** Create a dedicated Entra ID user for this purpose and assign it Owner on the Azure subscription.

### Step 6: Wait for Migration to Complete

- An email is sent to the user who queued the migration.
- After **5-10 minutes**, you can check status at `https://dev.azure.com/{org-name}`.
- When complete, another email is sent.
- Duration depends on collection size — small collections take minutes, large ones can take hours.

> **Limit**: Each Entra ID tenant is limited to **5 imports per 24-hour period**. Only queued imports count.

### Step 7: Validate the Test Run Organization

**YOU manually verify:**

1. **Sign in** to `https://dev.azure.com/{org-name}-dryrun`
2. **Check projects** — are all projects present?
3. **Check repositories** — can you browse code? Is Git/TFVC history intact?
4. **Check work items** — open a sample, verify history, attachments, links.
5. **Check build definitions** — are pipeline definitions present?
6. **Check area paths and iterations** — correct structure?
7. **Check teams** — team membership and settings.
8. **Check dashboards** — do they render correctly?
9. **Check permissions** — spot-check user access and security groups.
10. **Check identity mapping** — did Active users land correctly? Can they sign in?

### Step 8: Document Findings

Record:
- [ ] Any missing data
- [ ] Any errors or discrepancies
- [ ] Any identity mapping issues
- [ ] Whether you're satisfied with the result

### Step 9: Decide Next Steps

| Result | Action |
|--------|--------|
| Everything looks good | Proceed to Phase 5 (Production Run) |
| Identity mapping issues | Fix Entra ID sync, re-run `prepare`, re-do test run |
| Process template issues | Fix in on-prem, re-validate, re-prepare, re-do test run |
| Data issues | Investigate, potentially contact Microsoft support |

---

## Important Notes

- **Subsequent test runs take longer** due to cleanup of previous resources.
- **You can do as many test runs as needed** before the production run.
- Test run organizations are **automatically deleted after 45 days**.
- You must **manually delete** a test run org before running another test or production migration.

---

## Summary: Tool vs You

| Action | Who |
|--------|-----|
| Parse and validate migration.json | **Tool** |
| Queue migration to Azure | **Tool** |
| Create organization and import data | **Microsoft's service** |
| Send email notifications | **Microsoft's service** |
| Set ImportType to DryRun | **You** |
| Delete previous test run orgs | **You** |
| Disable IE ESC on Windows Server | **You** |
| Run `Migrator import` command | **You** |
| Sign in to Entra ID (must be AAD account, not MSA) | **You** |
| Validate all data in the test org | **You** |
| Decide whether to proceed to production | **You** |

---

## Automation

- `scripts/07-run-import.ps1 -ImportType DryRun` — Automates the import command
- `dry-run/` folder — Provides a full 5-step orchestrated test migration (preflight → prepare → execute → validate → cleanup)

See the main `README.md` for details.
