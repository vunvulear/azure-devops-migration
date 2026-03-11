# Identity Mapping — Active Directory → Microsoft Entra ID

Identity mapping is one of the most critical aspects of the migration. It determines who retains access and how history is attributed in the new cloud organization.

---

## How It Works

1. The `Migrator prepare` command scans the collection for all user identities.
2. It connects to your Microsoft Entra ID tenant to find matching accounts.
3. It generates an **IdentityMapLog.csv** file mapping on-prem AD identities to Entra ID identities.
4. You review and fix the mapping before migration.
5. During import, the mapping is used to assign ownership of work items, commits, etc.

---

## Identity Types After Migration

### Active Identities
- User was matched to an Entra ID account.
- Marked as **Active** in `Expected Import Status` column.
- **Can** sign in to Azure DevOps Services.
- **Receive** a license.
- **Appear** as users in the organization.
- Retain full access to their work items, commits, and history.

### Historical Identities
- User was **not matched** or was explicitly marked as historical.
- Identities without any line entry in the file also become historical.
- **Cannot** sign in to Azure DevOps Services.
- **Do not** receive a license.
- **Do not** appear as users in the organization.
- Their **name is preserved** in history (searchable), but the person has no access.

> **Important**: Once an identity is imported as historical, it **cannot** be converted to active. This is irreversible.

---

## What YOU Must Do

### Review IdentityMapLog.csv
After running `Migrator prepare`, carefully review the generated CSV:

1. **Check every "No Match Found" entry** — These users were not found in Entra ID.
   - Is the user still active at the company? → Ensure their AD account is synced to Entra ID via Entra ID Connect.
   - Is the user a contractor with a different domain? → Create a guest account in Entra ID first.
   - Has the user left the company? → Leave as historical (or remove the entry).

2. **Verify correct matches** — Ensure each on-prem identity maps to the correct Entra ID account.
   - Check for renamed accounts or domain migrations that may cause wrong matches.

3. **Handle duplicates** — If multiple on-prem identities map to the same Entra ID account, keep only the primary one as Active.

### Fix Matching Issues — Create or Recreate Users in Entra ID

The root cause of "No Match Found" is usually one of:
- Entra ID Connect is not syncing the user.
- The user's AD account was deleted or disabled.
- The user is an external contractor not in your AD.

**For every unmatched user who needs access, you MUST create or recreate them in Entra ID before migration:**

| Situation | Resolution |
|-----------|------------|
| User in AD, not synced | Fix Entra ID Connect filters/scope, re-sync |
| User in excluded OU | Move to synced OU or add OU to sync scope |
| AD account deleted/disabled | Create a new cloud-only user in Entra ID (Azure Portal → Entra ID → Users → New user) |
| External contractor | Create a Guest user in Entra ID (Azure Portal → Entra ID → Users → New guest user) |
| UPN mismatch | Ensure the Entra ID UPN or mail attribute matches the on-prem identity |

See `approach/02-prerequisites.md` section 2a for detailed PowerShell commands to create users.

After creating/fixing users:
1. **Re-run** `Migrator prepare` to regenerate the identity map.
2. **Re-check** IdentityMapLog.csv — previously unmatched users should now appear as Active.
3. Repeat until all required users are Active.

> **This is irreversible**: Once imported as Historical, an identity cannot become Active. Get every user created in Entra ID before migration.

---

## Licensing and Access Levels After Migration

- All **Active** users automatically receive a license during migration.
- The auto-assigned access level **may not match** what the user had on-premises.
- You have until the **first of the following month** to correct license assignments.
- If you don't link an Azure subscription and purchase correct licenses by then, unpaid licenses are revoked.
- **Visual Studio Subscriptions** are not assigned by default but are automatically upgraded on first sign-in if the work organization is linked correctly.
- **Test run organizations**: Licenses are free for the lifetime of the test org (45 days).

### Restoring On-Premises Access Levels

The migration tool does **not** preserve the exact access level assignment (Stakeholder, Basic, Basic + Test Plans, VS Enterprise). You must manually restore these post-migration.

**Before migration (prerequisite step):**
- Export all user access levels from on-prem (see `approach/02-prerequisites.md` section 2a).
- Save the export as your **access level reference sheet**.

**After migration (Phase 6 step):**
- Compare the auto-assigned access levels with your reference sheet.
- Correct any mismatches in: Organization Settings → Users → select user → Change access level.
- Use the Azure DevOps REST API or CLI to bulk-update if you have many users:
  ```powershell
  # Example: Set a user to Basic access level using Azure DevOps CLI
  az devops user update --user "john.doe@yourcompany.com" --license-type express --org https://dev.azure.com/yourorg
  ```

| On-Prem Access Level | Azure DevOps Services Equivalent | CLI `--license-type` value |
|---------------------|----------------------------------|---------------------------|
| Stakeholder | Stakeholder | `stakeholder` |
| Basic | Basic | `express` |
| Basic + Test Plans | Basic + Test Plans | `advanced` |
| VS Enterprise subscriber | VS Enterprise (auto-detected on sign-in) | N/A (automatic) |

See `execution/phase-6-post-migration.md` for the detailed post-migration access level restoration steps.

---

## Best Practices

- **Export on-prem access levels early** — do this well before migration so you have time to reconcile.
- **Create all missing Entra ID users early** — don't leave this to migration day.
- Run `Migrator prepare` early (even before your planned migration window) to review the identity map.
- Fix Entra ID sync issues well in advance.
- Communicate to former employees or contractors that their history will be preserved but they won't have access.
- Keep a copy of the identity map **and** the access level export for auditing purposes.
- Plan for **bulk access level correction** immediately after migration — have the reference sheet and scripts ready.
