# Human Inputs Checklist

Every point in the migration flow where **you** must provide a decision, a value, or perform an action that cannot be automated. Use this document to **prepare all inputs in advance** so migration day runs smoothly.

---

## How to Use This Document

1. Work through **Section A (Pre-Migration Preparation)** days or weeks before migration.
2. Fill in every value in the **Input Worksheet** (Section B) before starting Phase 1.
3. During execution, use the **Phase-by-Phase Quick Reference** (Section C) to know exactly when each input is needed.

---

# Section A: Pre-Migration Preparation

Gather all of the following **before** you begin any migration phase.

## A1. Environment Information

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 1 | **Azure DevOps Server version** | __________ | Phase 1, 2 | Admin Console → Application Tier → right-click server name |
| 2 | **Azure DevOps Server URL** | `http://________/DefaultCollection` | Phase 1, 2 | Admin Console → Application Tier → URLs. Note: Server 2022 uses no `/tfs` prefix and no `:8080` port. |
| 3 | **Collection name** | __________ | Phase 1, 2, 3 | Admin Console → Team Project Collections |
| 4 | **SQL Server instance name** | __________ | Phase 1, 2, 3 | Admin Console → Application Tier → Data Tier Summary |
| 5 | **Collection database name** | __________ | Phase 3 | Server 2022: `AzureDevOps_<CollectionName>`. Older: `Tfs_<CollectionName>`. Verify in SSMS. |
| 6 | **Configuration database name** | __________ | Phase 1, 2 | Server 2022: `AzureDevOps_Configuration`. Older: `Tfs_Configuration`. Verify in SSMS. |
| 7 | **Application Tier server name** | __________ | Phase 1, 2 | The server where Azure DevOps Server is installed |
| 8 | **Collection database size (GB)** | __________ | Phase 3 | SSMS → right-click DB → Properties → General → Size |

## A2. Azure / Cloud Information

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 9 | **Entra ID tenant domain** | `________.onmicrosoft.com` | Phase 1, 2 | Azure Portal → Entra ID → Overview → Primary domain |
| 10 | **Target Azure region code** | __________ | Phase 1, 2, 3 | Choose from: `CUS`, `WEU`, `AUE`, `SBR`, `IND`, `CCA`, `SEA` |
| 11 | **Desired organization name** | __________ | Phase 2, 3, 5 | Your choice (e.g., `contoso`) — check availability at dev.azure.com |
| 12 | **Temporary org name (for import)** | __________ | Phase 3, 4, 5 | Your choice (e.g., `contoso-import`) |
| 13 | **Azure subscription ID (for billing)** | __________ | Phase 3, 6 | Azure Portal → Subscriptions |
| 13a | **Azure tenant ID** | __________ | Phase 3, 4, 5 | Azure Portal → Entra ID → Overview → Tenant ID. Required for `Connect-AzAccount -TenantId` when MFA is enabled. |
| 14 | **Azure Storage Account name** | __________ | Phase 3 | Your choice — must be globally unique, lowercase |
| 15 | **Azure Storage Container name** | __________ | Phase 3 | Your choice (e.g., `migration`) |

## A3. Identity & Access Decisions

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 16 | **Entra ID sign-in account** (for Migrator prepare/import) | __________ | Phase 2, 4, 5 | Must have read access to all Entra ID users AND be in the tenant |
| 17 | **Organization owner account (MUST be Entra ID)** | __________ | Phase 4, 5 | The Entra ID account that signs in during `Migrator import` becomes the owner. **MUST be a Microsoft Entra ID account** (e.g., `admin@yourtenant.onmicrosoft.com`), NOT a Microsoft Account (@outlook.com, @hotmail.com). MSA accounts are rejected with error VS403251. Create a dedicated Entra ID user and assign Owner on the Azure subscription. |
| 18 | **Number of on-prem users (active)** | __________ | Phase 2, 6 | Admin Console → Access Levels |
| 19 | **Entra ID Connect configured?** | Yes / No | Prerequisites | Check with IT department |
| 20 | **"Restrict org creation" policy?** | Yes / No | Prerequisites | Azure Portal → Entra ID → User settings → Restrict org creation |

## A4. Scheduling Decisions

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 21 | **Test run date** | __________ | Phase 4 | Your choice — plan for a low-impact day |
| 22 | **Production migration date** | __________ | Phase 5 | Your choice — plan maintenance window |
| 23 | **Maintenance window start time** | __________ | Phase 3, 5 | Coordinate with stakeholders |
| 24 | **Maintenance window duration (hours)** | __________ | Phase 3, 5 | Depends on collection size — estimate from test run |
| 25 | **Post-migration validation period (days)** | __________ | Phase 6 | Recommended: 14–28 days before decommissioning on-prem |

## A5. Data Package Method Decision

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 26 | **Migration method** | DACPAC / SQL Azure VM | Phase 3 | DACPAC if DB ≤ 150 GB, SQL VM if larger. `Migrator validate` will advise. |
| 27 | **DACPAC output path** (if DACPAC) | __________ | Phase 3, 5 | Your choice — needs disk space ≥ DB size (e.g., `D:\DACPAC\`) |
| 28 | **SQL Azure VM IP** (if SQL VM) | __________ | Phase 3 | Azure Portal → VM → Networking → Public IP |
| 29 | **SQL login username** (if SQL VM) | __________ | Phase 3 | Your choice for the SQL login created on the VM |
| 30 | **SQL login password** (if SQL VM) | __________ | Phase 3 | Your choice — strong password |

## A6. Rollback Preparation

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 31 | **SQL backup path** | __________ | Pre-migration | Your choice (e.g., `D:\Backups\`) |
| 32 | **Rollback communication contact** | __________ | Rollback plan | Who sends the rollback/success notification |
| 33 | **Rollback notification distribution list** | __________ | Rollback plan | Email list or Teams channel for notifications |

## A7. Post-Migration Preparation

Prepare these **before** migration day so you can execute them immediately after.

| # | Input | Your Value | Where Used | How to Find It |
|---|-------|-----------|------------|----------------|
| 34 | **On-prem access level export** (file) | __________ | Phase 6 | Export from Admin Console → Access Levels (see `approach/02-prerequisites.md` section 2a) |
| 35 | **List of marketplace extensions** | __________ | Phase 6 | On-prem → Organization Settings → Extensions — screenshot or list |
| 36 | **List of service connections** | __________ | Phase 6 | Per project: Project Settings → Service Connections — document names, types, target endpoints |
| 37 | **List of agent pools & agents** | __________ | Phase 6 | On-prem → Organization Settings → Agent Pools — document pool names and agent names |
| 38 | **Variable group secrets inventory** | __________ | Phase 6 | Per project: Pipelines → Library — list groups with secret variables (values must be known) |
| 39 | **GitHub webhook URLs** (if applicable) | __________ | Phase 6 | GitHub repo settings → Webhooks |
| 40 | **External integration endpoints** | __________ | Phase 6 | Any webhooks, APIs, or tools pointing to on-prem server URL |
| 41 | **Teams notification channel/email** | __________ | Phase 6 | Where to send the "migration complete" message |
| 42 | **access-levels.csv for bulk update** | __________ | Phase 6 | Build from on-prem export: `UserEmail,AccessLevel` (stakeholder/express/advanced) |

---

# Section B: Input Worksheet

Copy this worksheet and fill it in completely before starting Phase 1.

```
============================================================
  MIGRATION INPUT WORKSHEET
============================================================

ENVIRONMENT
-----------
Azure DevOps Server Version:     ______________________________
Server URL:                      http://_____________/DefaultCollection
Collection Name:                 ______________________________
SQL Server Instance:             ______________________________
Collection Database:             ______________________________ (AzureDevOps_ or Tfs_ prefix)
Collection Database Size:        __________ GB

AZURE / CLOUD
-------------
Entra ID Tenant Domain:          ______________________.onmicrosoft.com
Target Azure Region:             __________ (CUS/WEU/AUE/SBR/IND/CCA/SEA)
Desired Organization Name:       ______________________________
Temporary Import Org Name:       ______________________________
Azure Tenant ID:                 ______________________________
Azure Subscription ID:           ______________________________
Storage Account Name:            ______________________________
Storage Container Name:          ______________________________

IDENTITY
--------
Migrator Sign-In Account:        ______________________________
Organization Owner Account:      ______________________________ (MUST be Entra ID, not MSA)
Active Users On-Prem:            __________
Entra ID Connect Configured:     Yes / No
Restrict Org Creation Policy:    Yes / No (if yes, owner allowlisted?)

SCHEDULING
----------
Test Run Date:                   ______________________________
Production Migration Date:       ______________________________
Maintenance Window Start:        ______________________________
Maintenance Window Duration:     __________ hours
Post-Migration Validation Period:__________ days

DATA PACKAGE
------------
Migration Method:                DACPAC / SQL Azure VM
DACPAC Output Path:              ______________________________
  (or) SQL VM Public IP:         ______________________________
  (or) SQL Login Username:       ______________________________
  (or) SQL Login Password:       ______________________________

ROLLBACK
--------
SQL Backup Path:                 ______________________________
Rollback Contact:                ______________________________
Notification Distribution List:  ______________________________

POST-MIGRATION
--------------
Access Level Export File:         ______________________________
Marketplace Extensions List:      ______________________________
Service Connections Documented:   Yes / No
Agent Pools Documented:           Yes / No
Secret Variables Documented:      Yes / No
access-levels.csv Prepared:       Yes / No

============================================================
```

---

# Section C: Phase-by-Phase Quick Reference

When each input is needed, in execution order.

---

## Prerequisites (before Phase 1)

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Upgrade server (if needed) | Server version decision | 1 | **Yes** — cannot proceed without supported version |
| Entra ID Connect setup | IT coordination, tenant domain | 9, 19 | **Yes** — users won't map without it |
| Create/recreate users in Entra ID | User list from on-prem, Entra ID access | 16, 18 | **Yes** — missing users become Historical (irreversible) |
| Export access levels | Admin Console access | 34 | **Yes** — needed for Phase 6, hard to get after detach |
| Reserve org name | Desired org name | 11, 12 | No — but recommended |
| Document on-prem state | Extensions, service connections, agents, secrets | 35, 36, 37, 38, 39, 40 | **Yes** — impossible to retrieve after decommission |
| Check "Restrict org creation" policy | Entra ID admin access | 20 | **Yes** — migration fails if owner not allowlisted |

---

## Phase 1: Validate

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Run `Migrator validate` | Collection URL, tenant domain, region | 2, 3, 9, 10 | **Yes** |
| Fix process template errors (if any) | **Decision**: fix XML or accept Hosted XML | — | **Yes** if errors found |
| Confirm validation passed | **Decision**: proceed or investigate warnings | — | **Yes** |

---

## Phase 2: Prepare

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Run `Migrator prepare` | Collection URL, tenant domain, region | 2, 3, 9, 10 | **Yes** |
| Entra ID sign-in prompt | Sign-in credentials with tenant read access | 16 | **Yes** — interactive sign-in required |
| Review IdentityMapLog.csv | **Decision** per user: Active or Historical | — | **Yes** — irreversible after import |
| Fix unmatched users | Entra ID admin access to create/recreate users | 16 | **Yes** — re-run prepare after fixes |
| Fill in org name in migration.json | Organization name | 11 or 12 | **Yes** |

---

## Phase 3: Prepare Infrastructure

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| **Detach collection** | **Approval**: team notified, maintenance window started | 23 | **Yes** — takes collection offline |
| Choose DACPAC vs SQL VM | Database size, method decision | 26 | **Yes** |
| Generate DACPAC | SQL instance, DB name, output path | 4, 5, 27 | **Yes** |
| **(or)** Provision SQL Azure VM | Azure region, VM size, SQL login/password | 10, 28, 29, 30 | **Yes** |
| Create Storage Account | Azure subscription, region, storage name | 10, 13, 14, 15 | **Yes** |
| Generate SAS token | Azure Portal access | — | **Yes** |
| Complete migration.json | SAS token, DACPAC filename, org name, ImportType | 11/12, 14, 15 | **Yes** |

---

## Phase 4: Test Run

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Delete previous test run org (if any) | Azure DevOps Services admin access | — | **Yes** if previous test exists |
| Set ImportType to DryRun | Text editor | — | **Yes** |
| Run `Migrator import` | Path to migration.json | — | **Yes** |
| Entra ID sign-in prompt | Sign-in credentials (becomes org owner) | 17 | **Yes** — interactive sign-in required |
| Validate test run organization | **Decision**: accept result or re-do | — | **Yes** — gate for production |
| **GO / NO-GO decision** | Stakeholder approval to proceed to production | — | **Yes** |

---

## Phase 5: Production Run

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Delete test run org | Azure DevOps Services admin access | — | **Yes** |
| **Detach collection (again)** | **Approval**: maintenance window active, team notified | 22, 23 | **Yes** — point of no return |
| Generate fresh DACPAC (or restore to VM) | SQL instance, DB name, output path | 4, 5, 27 | **Yes** |
| Refresh SAS token (if expired) | Azure Portal access | — | Conditional |
| Set ImportType to ProductionRun | Text editor, final org name | 11/12 | **Yes** |
| Run `Migrator import` | Path to migration.json | — | **Yes** |
| Entra ID sign-in prompt | Sign-in credentials (permanent org owner) | 17 | **Yes** — interactive sign-in required |
| Verify migration | **Decision**: accept or rollback | — | **Yes** |

---

## Phase 6: Post-Migration

| Stop Point | What You Need | Input # | Blocking? |
|-----------|--------------|---------|-----------|
| Rename organization | Placeholder org access, desired name | 11 | No |
| Set up billing | Azure subscription ID | 13 | **Yes** — deadline: first of next month |
| Restore access levels | On-prem access level export, access-levels.csv | 34, 42 | **Yes** — deadline: first of next month |
| Configure build agents | Agent pool names, agent server access | 37 | **Yes** for CI/CD |
| Recreate service connections | Connection details, secrets, endpoints | 36 | **Yes** for CI/CD |
| Re-enter variable group secrets | Secret values | 38 | **Yes** for CI/CD |
| Reinstall extensions | Extension list | 35 | No — but recommended |
| Fix GitHub connections | Webhook URLs | 39 | Conditional |
| Notify teams | Distribution list, org URL | 33, 41 | **Yes** |
| **Decision**: decommission on-prem | Stakeholder approval after validation period | 25 | **Yes** |

---

# Section D: Blocking Input Summary

These inputs **will halt the migration** if not prepared in advance. Sorted by urgency.

| Priority | Input | When Needed | Consequence If Missing |
|----------|-------|------------|----------------------|
| **CRITICAL** | Entra ID Connect configured + all users created | Before Phase 2 | Users become Historical (irreversible, no access) |
| **CRITICAL** | Entra ID sign-in credentials (with tenant read access) | Phase 2, 4, 5 | Cannot run prepare or import |
| **CRITICAL** | Org owner must be Entra ID account (not MSA like @outlook.com) | Phase 4, 5 | Import fails with VS403251 |
| **CRITICAL** | "Restrict org creation" allowlist check | Phase 4, 5 | Migration fails with auth error |
| **CRITICAL** | On-prem access level export | Before Phase 3 detach | Cannot restore access levels post-migration |
| **HIGH** | Collection URL, SQL instance, tenant domain, region | Phase 1 | Cannot start validation |
| **HIGH** | Organization name decision | Phase 2 | Cannot complete migration.json |
| **HIGH** | DACPAC vs SQL VM decision | Phase 3 | Cannot prepare data package |
| **HIGH** | Azure Storage + SAS token | Phase 3 | Cannot complete migration.json |
| **HIGH** | Maintenance window approval | Phase 3, 5 | Cannot detach collection |
| **HIGH** | GO/NO-GO decision after test run | Phase 4→5 | Cannot proceed to production |
| **MEDIUM** | Service connections, secrets, extensions inventory | Before Phase 6 | Delayed CI/CD restoration |
| **MEDIUM** | Azure subscription for billing | Phase 6 | Licenses revoked after grace period |
| **LOW** | External integration endpoints | Phase 6 | Broken webhooks/notifications |
