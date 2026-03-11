# Migration Approach Overview

## What is the Azure DevOps Data Migration Tool?

The [Azure DevOps Data Migration Tool](https://www.microsoft.com/en-us/download/details.aspx?id=54274) is the official Microsoft utility for performing a **high-fidelity "lift and shift"** of one Azure DevOps Server Collection into one new Azure DevOps Services Organization.

It is the only method that preserves:
- Original dates on TFVC changesets
- Changed dates on work item revisions
- Full history with original timestamps
- Identity linkage between on-prem AD and cloud Entra ID

## How the Tool Works (High Level)

The tool has three commands:

| Command | What it does | Who runs it |
|---------|-------------|-------------|
| `Migrator validate` | Scans the collection database (read-only). Checks size, collation, identities, process templates. Reports errors/warnings. | **You** run the command; the **tool** does the analysis |
| `Migrator prepare` | Connects to the collection AND to Microsoft Entra ID. Generates the `migration.json` spec file and `IdentityMapLog.csv`. | **You** run the command; the **tool** generates the files |
| `Migrator import` | Reads the `migration.json`, validates it, then **queues** the migration to Azure DevOps Services. The actual data transfer happens server-side in Azure. | **You** run the command; **Microsoft's service** does the import |

## Key Constraint: One Collection → One New Organization

- The tool creates a **brand-new** Azure DevOps Services organization per migration.
- You **cannot** migrate into an existing organization.
- You **cannot** merge multiple collections into one organization.
- The mapping is strictly **1:1** — one Team Project Collection = one Azure DevOps Services Organization.

## Tool Limitations

- **No modifications during migration** — the tool moves data as-is. Transformation happens separately after migration.
- **English only** — Azure DevOps Services only supports English. If your collection uses or previously used a non-English language, the tool cannot be used.
- **Unsupported scenarios**:
  - Moving between two Azure DevOps Services organizations
  - Moving between two Azure DevOps Server instances
- **Regional restrictions** — only specific Azure regions are supported (see `05-sizing-strategy.md`).
- **Per-pipeline retention policies** are not carried over — Azure DevOps Services uses project-level retention.
- **Release candidates (RC)** of Azure DevOps Server are not supported — must be RTW.

## Process Model Behavior After Migration

| Source Project State | Target Process Model |
|---------------------|---------------------|
| Created from Agile/Scrum/CMMI, **never customized** | Inherited |
| Any customizations present | Hosted XML |

- If Hosted XML is needed, the tool enables it automatically during migration.
- Each customized project gets its **own** Hosted XML process (30 customized projects = 30 processes).
- After migration, you can upgrade Hosted XML projects to Inherited.

## Migration Tool Process (7 Steps)

1. Complete prerequisites (upgrade server, set up Entra ID, download tool)
2. Validate each collection you want to migrate
3. Generate migration files (`prepare` command)
4. Prepare infrastructure (detach, DACPAC/SQL VM, storage, SAS token)
5. Perform a test run (dry run)
6. Perform the production migration
7. Post-migration tasks (validate content, billing, agents, notify teams)

## References

- [Migration Overview](https://learn.microsoft.com/azure/devops/migrate/migration-overview)
- [Data Migration Tool Download](https://www.microsoft.com/en-us/download/details.aspx?id=54274)
- [Get Started](https://learn.microsoft.com/azure/devops/migrate/migration-get-started)
