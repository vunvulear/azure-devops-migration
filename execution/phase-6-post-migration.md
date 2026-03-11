# Phase 6: Post-Migration Tasks

**Goal**: Configure the new Azure DevOps Services organization, validate content, and transition your team from on-premises to cloud.

**Prerequisite**: Phase 5 production migration completed successfully.

> **Before starting**: Ensure you have prepared inputs #13, #25, #34–42 in [`human-inputs-checklist.md`](human-inputs-checklist.md). Have the access level export and service connection inventory ready.

---

## The Tool Does NOTHING in This Phase

Everything below is manual work performed by you and your team.

---

## Step 1: Validate Migrated Content

**WHO**: Project Collection Administrators

Immediately after migration, verify all critical components:

- [ ] **Source code** — All repositories accessible, history intact
- [ ] **Build history** — Complete, matches source
- [ ] **Area paths** — Present and correctly structured
- [ ] **Work items** — Sample check for data integrity, relationships, attachments
- [ ] **Permissions & security** — User access, groups, security settings
- [ ] **Service connections & pipelines** — Definitions present (connections need recreation)
- [ ] **Dashboards & widgets** — Render correctly, show expected data

> **Note**: Users may not appear in the Users hub until they **sign in for the first time**. If users are missing, have them sign in and then recheck.

> **Critical**: Do NOT decommission or destroy your on-premises environment until validation is complete.

---

## Step 2: Rename Organization (Optional)

If you used the name reservation strategy:

1. Rename the placeholder org to free your desired name.
2. Immediately rename the migrated org to the desired name.

> Renaming releases the name instantly. Deleting can take up to 1 hour.

For details: [Rename your organization](https://learn.microsoft.com/en-us/azure/devops/organizations/accounts/rename-organization)

---

## Step 3: Set Up Billing

Link your Azure subscription to the new organization for billing:

- Navigate to: Organization Settings → Billing → Set up billing
- Select the Azure subscription identified in prerequisites
- If migrating multiple collections, use the same subscription for all orgs and enable [multi-organization billing](https://learn.microsoft.com/en-us/azure/devops/organizations/billing/billing-faq)

**Grace period**: You have until the **first day of the month after migration** to:
- Link the subscription
- Purchase correct number of licenses
- Assign proper access levels

> After the grace period, unpaid licenses are revoked.

---

## Step 4: Restore Access Levels to Match On-Premises

The migration tool assigns licenses automatically, but the assigned access level **may not match** what users had on-premises. You must restore the correct access levels using the export you created in the prerequisites phase.

### Step 4a: Compare Access Levels

1. Open the **on-prem access level export** you saved during prerequisites (see `approach/02-prerequisites.md` section 2a).
2. In the new organization, go to: **Organization Settings → Users**.
3. Compare each user's cloud access level against their on-prem access level.

| On-Prem Access Level | Azure DevOps Services Equivalent |
|---------------------|----------------------------------|
| Stakeholder | Stakeholder |
| Basic | Basic |
| Basic + Test Plans | Basic + Test Plans |
| VS Enterprise subscriber | VS Enterprise (auto on first sign-in) |
| MSDN Platforms | Basic |

### Step 4b: Fix Mismatched Access Levels (Manual — Small Number of Users)

For each user with wrong access:
1. Organization Settings → Users
2. Click the user → **Change access level**
3. Select the correct level

### Step 4c: Fix Mismatched Access Levels (Bulk — Large Number of Users)

Use the Azure DevOps CLI or REST API to bulk-update access levels:

**Install Azure DevOps CLI extension (if not already):**
```powershell
az extension add --name azure-devops
az login
az devops configure --defaults organization=https://dev.azure.com/yourorg
```

**Bulk update from a CSV file:**

Prepare a CSV (`access-levels.csv`) with columns: `UserEmail,AccessLevel`
```csv
john.doe@yourcompany.com,express
jane.smith@yourcompany.com,advanced
contractor@external.com,stakeholder
```

Access level values:
- `stakeholder` = Stakeholder
- `express` = Basic
- `advanced` = Basic + Test Plans

```powershell
# Bulk update access levels from CSV
$users = Import-Csv -Path .\access-levels.csv
foreach ($user in $users) {
    Write-Host "Updating $($user.UserEmail) to $($user.AccessLevel)..."
    az devops user update --user $user.UserEmail --license-type $user.AccessLevel --org https://dev.azure.com/yourorg
}
```

**Using the REST API directly:**
```powershell
$org = "yourorg"
$pat = "your-pat-token"
$base64Auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
$headers = @{ Authorization = "Basic $base64Auth"; "Content-Type" = "application/json" }

# List all users and their current access levels
$url = "https://vsaex.dev.azure.com/$org/_apis/userentitlements?top=10000&api-version=7.1-preview.3"
$result = Invoke-RestMethod -Uri $url -Headers $headers -Method Get
$result.members | Select-Object -Property @{N='User';E={$_.user.principalName}}, @{N='AccessLevel';E={$_.accessLevel.accountLicenseType}} | Format-Table
```

### Step 4d: Verify Visual Studio Subscribers

- VS Enterprise/Professional subscribers are **not** auto-assigned during migration.
- They are automatically upgraded on **first sign-in** if their work organization is correctly linked.
- Ask VS subscribers to sign in and verify their license was detected.
- If not detected: check that the user's VS subscription is linked to the same email used in Entra ID.

### Step 4e: Verify Access Level Counts

Confirm totals match what you had on-prem:

| Access Level | On-Prem Count | Cloud Count | Match? |
|-------------|---------------|-------------|--------|
| Stakeholder | ___ | ___ | [ ] |
| Basic | ___ | ___ | [ ] |
| Basic + Test Plans | ___ | ___ | [ ] |
| VS Enterprise | ___ | ___ | [ ] |

> **Deadline**: You have until the **first of the month after migration** to fix access levels. After that, unpaid licenses are revoked.

---

## Step 5: Configure Build Agents

Build/release definitions are migrated, but **agents and pools are NOT**.

**YOU must:**

1. Reconnect self-hosted agents to the new organization.
2. Clear agent caches to avoid issues with stale TFVC/Git pointers:
   - See [Refresh caches on client computers](https://learn.microsoft.com/en-us/azure/devops/server/admin/manage-server-configuration)
3. Create/configure new agent pools in: Organization Settings → Agent Pools
4. Update pipeline configurations to reference the correct pool names.
5. If using Microsoft-hosted agents, no reconfiguration needed.

---

## Step 6: Recreate Service Connections

Service connections (endpoints) are **NOT migrated**.

**YOU must manually recreate:**

- [ ] Azure Resource Manager connections
- [ ] GitHub / GitHub Enterprise connections
- [ ] Docker registry connections
- [ ] NuGet / npm feed connections
- [ ] Any other external service connections

Navigate to: Project Settings → Service Connections → New service connection

---

## Step 7: Re-enter Secrets in Variable Groups

Variable group **secret values** are not migrated (non-secret values are).

**YOU must:**
- Go to: Pipelines → Library → Variable Groups
- Re-enter all secret/encrypted variable values

---

## Step 8: Reinstall Marketplace Extensions

Extensions are **NOT migrated**.

**YOU must:**
- Go to: Organization Settings → Extensions → Browse Marketplace
- Reinstall all previously used extensions
- Some may require updated licenses

---

## Step 9: Fix Azure Boards / GitHub Connections

If you had GitHub Enterprise Server connections:
- The callback URL is invalid after migration.
- **Option A**: Remove and recreate the connection in Azure Boards.
- **Option B**: Edit the webhook URL in GitHub to: `https://dev.azure.com/{OrgName}/_apis/work/events?api-version=5.2-preview`

---

## Step 10: Update TFVC Workspaces

Users of **TFVC with local workspaces** must:
- Remap workspaces to the new Azure DevOps Services organization URL
- Old on-prem workspace mappings will not work

---

## Step 11: Update Git Remotes

**Git users** must update their remote URLs:

```bash
git remote set-url origin https://dev.azure.com/{OrgName}/{ProjectName}/_git/{RepoName}
```

---

## Step 12: Update External Integrations

- [ ] Webhooks pointing to on-prem server → update URLs
- [ ] CI/CD integrations in external tools → update endpoints
- [ ] API consumers → update base URLs
- [ ] Slack/Teams notifications → reconfigure
- [ ] IDE configurations (Visual Studio, VS Code) → update server connection

---

## Step 13: Notify Your Teams

Once validation is complete and infrastructure is reconfigured:

1. **Open the organization** to all users.
2. Send the migration completion notification (template in `approach/06-rollback-plan.md`).
3. Ask users to:
   - Sign in to verify access
   - Pull code to verify repo access
   - Report any issues

---

## Step 14: Install Extensions (Optional)

Browse the [Visual Studio Marketplace](https://marketplace.visualstudio.com/azuredevops) for additional extensions you may want.

---

## Step 15: Plan On-Premises Decommission

After a validation period (recommended: **2-4 weeks**):

- [ ] Confirm all users are working in the cloud org
- [ ] Confirm no one is still accessing on-prem
- [ ] Take a final backup of the on-prem databases for archival
- [ ] Decommission or archive the Azure DevOps Server

---

## Post-Migration Checklist

- [ ] Migrated content validated
- [ ] Organization renamed (if applicable)
- [ ] Billing linked to Azure subscription
- [ ] Access levels restored to match on-premises (using access level export)
- [ ] Bulk access level update script run (if applicable)
- [ ] VS subscribers verified
- [ ] Build agents reconfigured
- [ ] Service connections recreated
- [ ] Variable group secrets re-entered
- [ ] Marketplace extensions reinstalled
- [ ] GitHub connections fixed
- [ ] TFVC workspaces remapped
- [ ] Git remotes updated
- [ ] External integrations updated
- [ ] Teams notified
- [ ] On-prem decommission planned

---

## Summary: Everything Is YOU

| Action | Who |
|--------|-----|
| Validate migrated content | **You** |
| Rename organization | **You** |
| Set up billing | **You** |
| Restore access levels to match on-prem | **You** |
| Configure build agents | **You** |
| Recreate service connections | **You** |
| Re-enter secrets | **You** |
| Reinstall extensions | **You** |
| Fix GitHub connections | **You** |
| Update workspaces and remotes | **You + Users** |
| Update external integrations | **You** |
| Notify teams | **You** |
| Decommission on-prem | **You** |

---

## Automation

- `scripts/08-post-migration.ps1` — Validates the cloud org and bulk-restores access levels
- `production/04-validate-production.ps1` — Deep validation with project/repo/work item/build counts
- `production/05-restore-access-levels.ps1` — Bulk access level restore with `-WhatIf` support
- `production/06-post-migration-tasks.ps1` — Interactive guided checklist covering all 14 tasks above (pausable/resumable)

See the main `README.md` for details.
