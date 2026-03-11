# Phase 2: Generate Migration Files (Prepare Command)

**Goal**: Run the Data Migration Tool's `prepare` command to generate the two critical migration files: `import.json` (the migration specification) and `IdentityMapLog.csv`.

**Prerequisite**: Phase 1 validation passed with no errors.

> **Before starting**: Ensure you have filled in inputs #9, #11, #16–20 in [`human-inputs-checklist.md`](human-inputs-checklist.md). Identity inputs are **critical and irreversible**.

---

## What the TOOL Does

- Runs a **full re-validation** of the collection (same as Phase 1).
- Scans the collection for **all user identities**.
- Connects to **Microsoft Entra ID** to match on-prem AD identities with Entra ID accounts.
- Generates two files:
  - **`import.json`** — the migration specification file (partially filled). Note: some documentation refers to this as `migration.json`, but the tool actually generates `import.json`.
  - **`IdentityMapLog.csv`** — the identity map between AD and Entra ID.

## What YOU Do

Everything below is a manual step you perform.

---

### Step 0 (Pre-Requisite): Ensure All Users Exist in Entra ID

Before running `prepare`, you **must** have already:

1. Exported the list of on-prem users and their access levels (see `approach/02-prerequisites.md` section 2a).
2. Cross-referenced every active on-prem user against Entra ID.
3. **Created or recreated** any missing users in Entra ID:
   - Synced users → fix Entra ID Connect scope
   - Deleted/disabled accounts → create new cloud-only users in Entra ID
   - External contractors → create Guest users in Entra ID
4. Verified all users now exist.

> **Why this matters**: The `prepare` command generates the identity map based on who exists in Entra ID **right now**. Missing users become Historical (irreversible).

### Step 1: Run the Prepare Command

> **Requirement**: This command needs **internet access** (connects to Entra ID). If your Azure DevOps Server has no internet, run from a bridge machine.

**From the Azure DevOps Server Application Tier:**
```cmd
Migrator prepare /collection:http://localhost/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS
```

**From a remote machine:**
```cmd
Migrator prepare /collection:http://yourserver/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS /connectionString:"Data Source=yourserver\SQLEXPRESS;Initial Catalog=AzureDevOps_Configuration;Integrated Security=True"
```

> **URL and database notes**: See Phase 1 for important notes about URL format (no `/tfs`, no `:8080` in Server 2022) and database naming (`AzureDevOps_` prefix vs `Tfs_` prefix).

### Step 2: Sign In to Entra ID

When prompted, a Microsoft Entra ID sign-in window appears.

**YOU must sign in with:**
- An identity that belongs to the specified tenant domain.
- A user who has **permission to read information about all users** in the Entra ID tenant.

> **Critical**: Use your **production** Entra ID tenant — even for test runs. Do NOT use a test tenant, then switch to production for the real migration. This causes identity migration issues.

### Step 3: Review Generated Files

After successful completion, you'll find in the Data Migration Tool's log directory (e.g., `Logs/DefaultCollection/<timestamp>/`):
- `import.json` (the migration specification file)
- `IdentityMapLog.csv`

> **Note**: The file is named `import.json`, not `migration.json`. Some older documentation may refer to it as `migration.json`.

### Step 4: Review the Identity Map (IdentityMapLog.csv)

This is **the most important manual review step** in the entire migration.

**YOU must check:**

1. Open `IdentityMapLog.csv` in a spreadsheet.
2. Look at the `Expected Import Status` column:
   - **Active** — user was matched to an Entra ID account. They will have access post-migration.
   - **Historical** — user was NOT matched. They will NOT have access. Their name is preserved in history only.

3. For every entry marked as historical or "No Match Found":
   - Is the user still at the company? → **Create or fix their account in Entra ID** (see `approach/02-prerequisites.md` section 2a), then **re-run `prepare`**.
   - Is the user a contractor/external? → **Create a Guest user in Entra ID first**, then re-run `prepare`.
   - Has the user left? → Leave as historical. Their history is preserved.
   - Was the AD account deleted? → **Recreate as a cloud-only user in Entra ID**, then re-run `prepare`.

4. For Active entries — verify the match is **correct** (right person, right UPN).

> **Warning**: Once imported as historical, an identity **cannot** be made active. Get this right.

See `approach/04-identity-mapping.md` for detailed guidance.

### Step 5: Review the Migration Specification (import.json)

The `import.json` file is partially pre-filled. Most fields are auto-populated, but you need to fill in:

| Field | What to enter | When |
|-------|--------------|------|
| **Organization name** | The name of the new Azure DevOps Services org to create | Now |
| **Location (SAS key)** | SAS token for the Azure storage container | In Phase 3 |
| **DACPAC file name** | Name of the DACPAC file (with `.dacpac` extension) | In Phase 3 |
| **ImportType** | `DryRun` for test, `ProductionRun` for final | Before each run |

> **Note**: Each `import.json` is tied to a specific collection. You cannot reuse one generated for a different collection.

> **Note**: Test runs automatically append `-dryrun` to the organization name. You can change it after.

> **Important**: The `Source.Location` field is a full SAS URL (not just a SAS token). The correct format is:
> `https://<storageaccount>.blob.core.windows.net/<container>?sv=2022-11-02&ss=b&...`
> Make sure the `?` separator is present between the container name and the SAS parameters.

---

## Output of This Phase

After completing Phase 2, you should have:

- [ ] `import.json` — reviewed, org name filled in
- [ ] `IdentityMapLog.csv` — reviewed, all Active/Historical assignments verified
- [ ] All users who need access are marked as **Active** (no unintended Historical entries)
- [ ] On-prem access level export saved for use in Phase 6
- [ ] Confidence that identity mapping is correct

---

## Summary: Tool vs You

| Action | Who |
|--------|-----|
| Re-validate the collection | **Tool** |
| Scan all identities in the collection | **Tool** |
| Connect to Entra ID and match identities | **Tool** |
| Generate `import.json` and `IdentityMapLog.csv` | **Tool** |
| Run the `Migrator prepare` command | **You** |
| Sign in to Entra ID when prompted | **You** |
| Review every entry in `IdentityMapLog.csv` | **You** |
| Create/recreate missing users in Entra ID | **You** (with IT) |
| Fix Entra ID sync issues for unmatched users | **You** (with IT) |
| Fill in organization name in `import.json` | **You** |

---

## Automation

- `scripts/01-export-users-and-access-levels.ps1` — Automates Step 0 (user/access level export)
- `scripts/02-ensure-entra-users.ps1` — Automates Entra ID cross-reference and optional user creation
- `scripts/04-run-prepare.ps1` — Automates running the `prepare` command and analyzing the identity map

See the main `README.md` for details.
