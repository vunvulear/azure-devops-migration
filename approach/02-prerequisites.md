# Prerequisites

Everything that must be in place **before** you start running the Data Migration Tool.

---

## 1. Azure DevOps Server Version

- Must be on one of the **two latest releases** of Azure DevOps Server.
- Currently supported: **Azure DevOps Server 2022.1** or **2022.2**.
- If you're on an older version (TFS 2018, Azure DevOps Server 2019/2020), **upgrade first**.
- Do **not** upgrade to a Release Candidate (RC) — only RTW versions are supported.
- After a new RTW release, it can take **2-3 weeks** before migration support is available for that version.
- Support for a given version lasts approximately **6-8 months** (new version every 3-4 months).

### Action required (YOU do this):
- Check your current Azure DevOps Server version.
- If not on 2022.1 or 2022.2, plan and execute an upgrade before proceeding.

---

## 2. Microsoft Entra ID (Azure AD) Tenant

- You **must** have a functional Microsoft Entra ID tenant.
- Azure DevOps Services authenticates users via Entra ID (same way on-prem uses Active Directory).
- If your company already uses Microsoft 365, you likely already have a tenant.

### Action required (YOU do this):
- Confirm the Entra ID tenant exists and is the correct one (production, not test).
- Set up **Microsoft Entra ID Connect** to synchronize on-premises Active Directory identities and groups with Entra ID.
- Coordinate with your IT department to configure Entra ID Connect if not already in place.
- **Ensure ALL users who need access post-migration exist in Entra ID** — see section 2a below.

### Important:
- **Do NOT use a test Entra ID tenant for test runs and then a different production tenant for the production run** — this causes identity migration issues.
- Microsoft Accounts (MSAs) work for Azure DevOps Services auth but **cannot be mapped** during migration.
- **The `Migrator import` command requires an Entra ID account** (e.g., `admin@yourtenant.onmicrosoft.com`). Microsoft Accounts (MSA like `@outlook.com`) are rejected with error **VS403251**. Create a dedicated Entra ID user and assign it Owner on the Azure subscription.
- If your tenant has the **"Restrict organization creation"** policy enabled, the importing user must be added to the allowlist. This user must match the `AccountOwner` in `import.json`.

---

## 2a. Ensure All Users Exist in Entra ID (Create/Recreate If Necessary)

The Data Migration Tool maps on-prem AD identities to Entra ID identities. If a user does **not** exist in Entra ID, they become a **historical identity** (no access, irreversible). To prevent this, you must ensure every user who needs access is present in Entra ID **before** running `Migrator prepare`.

### Action required (YOU do this):

1. **Export the list of on-prem users and their access levels** from Azure DevOps Server:
   ```powershell
   # Run on the Azure DevOps Server Application Tier or any machine with access
   # Option A: Use the REST API (recommended, works across all versions)
   # The automation script 01-export-users-and-access-levels.ps1 does this
   Invoke-RestMethod -Uri "http://localhost/DefaultCollection/_apis/projects?api-version=6.0"

   # Option B: Use tfssecurity
   tfssecurity /imx * /collection:http://localhost/DefaultCollection
   ```

   > **Note on URL format**: Azure DevOps Server 2022 uses `http://localhost/DefaultCollection` (no `/tfs` prefix, no `:8080` port). Older versions may use `http://localhost:8080/tfs/DefaultCollection`.

   > **Note on SQL queries**: The `tbl_Identity` table does **not exist** in Azure DevOps Server 2022. The database schema has changed. Use the REST API approach instead of direct SQL queries for user enumeration. The automation script `01-export-users-and-access-levels.ps1` handles this automatically.

2. **Export access levels** (Basic, Basic + Test Plans, Stakeholder) from the on-prem Admin Console:
   - Azure DevOps Server Admin Console → Application Tier → Team Project Collections → Your Collection → **Access Levels**
   - Record which users have which access level (Stakeholder, Basic, Basic + Test Plans, VS Enterprise, etc.).
   - **Save this as a spreadsheet** — you will need it post-migration to restore matching access levels.

3. **Cross-reference with Entra ID** — For every active on-prem user, check if they exist in Entra ID:
   ```powershell
   # Requires Microsoft Graph PowerShell (Install-Module Microsoft.Graph.Users)
   Connect-MgGraph -Scopes "User.Read.All"
   # Check a specific user
   Get-MgUser -Filter "startsWith(displayName,'john.doe')"
   # Export all Entra ID users for comparison
   Get-MgUser -All | Select-Object DisplayName, UserPrincipalName, Mail | Export-Csv -Path .\EntraID_Users.csv -NoTypeInformation
   ```
   > **Note**: The older `AzureAD` module is deprecated. Use `Microsoft.Graph` instead. Script `02-ensure-entra-users.ps1` automates this step.

4. **Create missing users in Entra ID** for anyone not found:

   | Scenario | Action |
   |----------|--------|
   | User exists in on-prem AD but not synced to Entra ID | Fix Entra ID Connect sync scope/filters to include the user. Re-sync. |
   | User exists in AD but in an OU excluded from sync | Move user to a synced OU, or add the OU to the Entra ID Connect sync scope |
   | User is an external contractor (not in AD) | Create a **Guest user** in Entra ID: Azure Portal → Entra ID → Users → New guest user |
   | User's AD account was deleted/disabled | **Recreate** the user in Entra ID as a cloud-only account: Azure Portal → Entra ID → Users → New user |
   | User has a different email/UPN in Entra ID | Ensure the UPN or mail attribute matches what the migration tool expects |

   **Creating users via Azure Portal:**
   - Azure Portal → Microsoft Entra ID → Users → **New user** → Create new user
   - Fill in: Display name, User principal name, Password
   - The UPN should match the expected mapping (typically `user@yourcompany.com`)

   **Creating users via PowerShell:**
   ```powershell
   # Requires Microsoft Graph PowerShell (Install-Module Microsoft.Graph)
   Connect-MgGraph -Scopes "User.ReadWrite.All"

   $password = @{
       Password = 'TemporaryP@ss123!'
       ForceChangePasswordNextSignIn = $true
   }

   New-MgUser -DisplayName "John Doe" `
       -UserPrincipalName "john.doe@yourcompany.com" `
       -MailNickname "john.doe" `
       -AccountEnabled `
       -PasswordProfile $password
   ```

   **Creating guest users via PowerShell:**
   ```powershell
   New-MgInvitation -InvitedUserEmailAddress "contractor@external.com" `
       -InviteRedirectUrl "https://dev.azure.com/yourorg" `
       -InvitedUserDisplayName "External Contractor" `
       -SendInvitationMessage:$true
   ```

5. **Verify** all users now exist in Entra ID before proceeding to the `Migrator prepare` step.

> **Critical**: Complete this step BEFORE running `Migrator prepare`. The prepare command generates the identity map based on who exists in Entra ID at that moment. If a user is missing, they will be mapped as Historical and **cannot be changed to Active after migration**.

---

## 3. SQL Server Permissions

You need the following on the SQL Server hosting the Azure DevOps Server databases:

| Permission | Why |
|-----------|-----|
| **TFSEXECROLE** role | Required by the Data Migration Tool to read collection data |
| Connect to **Configuration database** | Tool reads server-level configuration |
| Connect to **Collection database** | Tool reads collection data for validation and prepare |

### Action required (YOU do this):
- Ensure your Windows account has the TFSEXECROLE role.
- Verify you can connect to both Configuration and Collection databases.

---

## 4. Project Collection Administrator

- You must be a **Project Collection Administrator** on the source collection.

### Action required (YOU do this):
- Verify your account has this role in Azure DevOps Server Admin Console.

---

## 5. Download the Data Migration Tool

- Download from: https://www.microsoft.com/en-us/download/details.aspx?id=54274
- Two zip files are available:
  - `DataMigrationTool_AzureDevOps2022.1_19.225.29538986.zip`
  - `DataMigrationTool_AzureDevOps2022.2_19.235.29659439.zip`
- Choose the one matching your Azure DevOps Server version.
- Copy the zip to one of your Azure DevOps Server **Application Tier** servers.
- Unzip it.

### Alternative:
- The tool can run from a different machine if that machine can connect to the Configuration database of your Azure DevOps Server instance (use `/connectionString` parameter).

### Action required (YOU do this):
- Download the correct zip for your server version.
- Unzip on the Azure DevOps Server Application Tier (or a machine with connectivity).
- Verify the tool works: `Migrator /help`

---

## 6. Reserve Your Organization Name

Since the tool creates a **new** organization, reserve your desired name early.

### Recommended approach:
1. Create a placeholder org with your desired name now (e.g., `https://dev.azure.com/contoso`).
2. When ready for final migration, rename the placeholder to free the name.
3. Migrate into a temporary name (e.g., `contoso-import`).
4. Immediately rename the migrated org to the desired name.
5. Optionally delete the old placeholder.

> **Tip**: Renaming releases the name instantly. Deleting can take up to 1 hour.

### Action required (YOU do this):
- Go to https://dev.azure.com and create a placeholder organization if you want a specific name.

---

## 7. Azure Subscription & Billing

- You'll need an Azure subscription to link for billing after migration.
- A **grace period** is granted until the first of the month following migration.
- During test runs, licenses are free for the lifetime of the test org.

### Action required (YOU do this):
- Identify which Azure subscription will be used for billing.
- Ensure you have owner/contributor access to that subscription.

---

## 8. Network & Internet Access

| Requirement | Why |
|------------|-----|
| `Migrator prepare` requires **internet access** | Connects to Microsoft Entra ID |
| `Migrator import` requires **internet access** | Queues migration to Azure |
| `Migrator validate` requires **access to SQL Server** | Reads collection database |

If your Azure DevOps Server has no internet, run `prepare` and `import` from a machine that has both intranet access to the server and internet access.

---

## Summary Checklist

- [ ] Azure DevOps Server is on version 2022.1 or 2022.2
- [ ] Microsoft Entra ID tenant is set up
- [ ] Entra ID Connect is synchronizing AD → Entra ID
- [ ] All active on-prem users verified to exist in Entra ID (created/recreated if missing)
- [ ] On-prem access levels exported and saved (Stakeholder, Basic, Basic + Test Plans, etc.)
- [ ] SQL Server TFSEXECROLE role granted
- [ ] Project Collection Administrator role confirmed
- [ ] Data Migration Tool downloaded and unzipped on App Tier
- [ ] Organization name reserved (optional)
- [ ] Azure subscription identified for billing
- [ ] **Azure tenant ID noted** (needed for `Connect-AzAccount -TenantId` when MFA is enabled)
- [ ] **Entra ID user created for import** (not an MSA — must be `@yourtenant.onmicrosoft.com` or similar AAD account)
- [ ] Internet access available (or a bridge machine identified)
- [ ] "Restrict org creation" policy checked on Entra ID tenant
- [ ] **IE Enhanced Security Configuration** disabled on Windows Server (required for Migrator auth window)
