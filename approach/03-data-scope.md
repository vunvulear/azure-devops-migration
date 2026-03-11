# Data Scope — What Gets Migrated and What Doesn't

Understanding what the Data Migration Tool includes and excludes is critical for planning.

---

## Included in Migration

The tool migrates everything inside the **Team Project Collection database**:

- **Source code** — Git repositories, TFVC branches/changesets (with original dates)
- **Work items** — All types, full revision history, attachments, links
- **Build definitions** — Classic and YAML pipeline definitions
- **Build history** — Build results and logs
- **Release definitions** — Classic release pipeline definitions
- **Release history** — Deployment history
- **Test plans, suites, and cases** — Including test results
- **Area paths and iteration paths**
- **Teams and team settings**
- **Queries** — Shared and personal queries
- **Dashboards** — Dashboard configurations and widgets
- **Azure Artifacts feeds** — Package feeds and packages
- **Wiki** — Project wikis (code wikis are in Git repos)
- **Permissions and security groups** — Project-level and collection-level
- **Identity history** — Tied to work items, changesets, commits

---

## Excluded from Migration

The following are **NOT** migrated by the tool:

| Excluded Item | Why | What to do |
|--------------|-----|-----------|
| **Reporting databases** (warehouse, SSRS) | Separate database, not part of collection | Recreate reports using Analytics in Azure DevOps Services |
| **SharePoint integrations** | Deprecated, not supported in Services | Migrate SharePoint content separately |
| **Lab Management** | Not available in Azure DevOps Services | Use alternative lab solutions |
| **Service connections** | Contain secrets, not stored in collection DB | Recreate manually in the new org |
| **Agent pools and agents** | Infrastructure-level, not in collection DB | Reconfigure agents against new org |
| **Variable group secrets** | Secrets not stored in exportable form | Re-enter secret values manually |
| **Marketplace extensions** | Organization-level, not in collection | Reinstall from Visual Studio Marketplace |
| **Per-pipeline retention policies** | Not supported in Services | Uses project-level retention instead |
| **OAuth/PAT tokens** | User-specific, not in collection | Users generate new tokens |
| **Webhooks to external systems** | URL references to on-prem server | Update URLs to point to new org |
| **GitHub Enterprise Server connections** | Callback URLs become invalid | Remove and recreate connections |

---

## Project Limits

- Azure DevOps Services enforces a limit of **1,000 projects** per organization.
- Microsoft recommends **300 or fewer** for best performance.
- If your collection exceeds this, consider splitting or deleting old projects before migration.

---

## Key Takeaway

The migration is **high fidelity for everything inside the collection database**. Everything outside the collection database (infrastructure, secrets, extensions, integrations) must be handled **manually** before or after migration.
