# Sizing Strategy — DACPAC vs SQL Azure VM

The Data Migration Tool supports two methods for transferring the collection database to Azure. The method depends on the **size** of your collection.

---

## Method 1: DACPAC (Small to Medium Collections)

A [DACPAC](https://learn.microsoft.com/en-us/sql/relational-databases/data-tier-applications/data-tier-applications) packages the collection database into a single file that gets uploaded to Azure Blob Storage.

### Size Limits for DACPAC
| Limit | Threshold |
|-------|-----------|
| Total database size (metadata + blobs) | **≤ 150 GB** |
| Largest individual table | **≤ 30 GB** |

### Pros
- Simpler process
- Faster for small collections
- No Azure VM needed

### Cons
- Cannot be used for large collections
- DACPAC generation requires sufficient disk space (temp directory on C: must hold at least the largest table)

---

## Method 2: SQL Azure VM (Large Collections)

For collections exceeding DACPAC limits, you must set up a SQL Server VM in Azure and restore the database there. The migration tool connects directly to that SQL instance.

### Size Limits for SQL Azure VM
| Limit | Threshold |
|-------|-----------|
| Database metadata size (warning) | **≤ 1,536 GB** |
| Database metadata size (hard limit) | **≤ 2,048 GB** |
| Blob size | **No limit** |

### Steps (high-level — details in `execution/phase-3-prepare-infra.md`)
1. Provision a SQL Azure VM in a **supported Azure region**.
2. Configure IP firewall exceptions for Azure DevOps Services.
3. Detach collection → backup database → restore on the Azure VM.
4. Create a SQL login with TFSEXECROLE.
5. Update `migration.json` to use a ConnectionString instead of a DACPAC reference.

### Pros
- Supports very large collections
- Data stays within Azure data center (fast transfer)

### Cons
- More complex setup
- Requires Azure VM costs during migration
- Must configure network/firewall correctly

---

## How to Determine Your Method

Run `Migrator validate` — the tool will tell you:
- If DACPAC is possible, it says nothing special about size.
- If DACPAC is **not** possible, it displays a warning that you must use the SQL Azure VM method.

The validation log (`DataMigrationTool.log`) also shows table sizes:
```
[Info] Table name              Size in MB
[Info] dbo.tbl_Content         38984
[Info] dbo.tbl_LocalVersion    1935
[Info] dbo.tbl_Version         238
```

---

## Can You Reduce Collection Size?

Before choosing the SQL VM method, consider cleaning up:

- **Old test results** — Can accumulate significantly.
- **Old build results** — Adjust retention policies, delete old builds.
- **Unused workspaces** — TFVC workspaces consume space.
- **Large Git repos** — Use `git-filter-repo` to strip large binaries.
- **Old attachments** — Work item attachments can add up.

> **Warning**: Once deleted, data cannot be recovered unless you restore from an older backup.

---

## Supported Azure Regions for Migration

The storage account (for DACPAC) and/or SQL Azure VM **must** be in a supported region. The organization is also created in this region.

| Region | Code |
|--------|------|
| Central United States | CUS |
| West Europe | WEU |
| Australia East | AUE |
| Brazil South | SBR |
| India South | IND |
| Canada Central | CCA |
| Asia Pacific (Southeast Asia) | SEA |

> **Note**: Even though Azure DevOps Services is available in more US regions, only **Central United States (CUS)** accepts new migrations for US-based orgs.

Check the [latest supported regions](https://learn.microsoft.com/en-us/azure/devops/migrate/migration-test-run) as this list can change.

---

## Storage Account Placement

- The Azure Storage Container **must** be in the **same geographical location** as the target Azure DevOps Services organization.
- Example: If migrating to Central US (CUS), the storage account must also be in Central US.
- Wrong placement = migration cannot start.
