# Phase 1: Validate the Collection

**Goal**: Run the Data Migration Tool's `validate` command to check your collection for migration readiness. Fix any errors before proceeding.

> **Before starting**: Ensure you have filled in inputs #1–10 in [`human-inputs-checklist.md`](human-inputs-checklist.md).

---

## What the TOOL Does

- Scans the collection database (**read-only**, no changes made).
- Checks: database size, SQL collation, identities, process templates.
- For each project, determines the target process model (Inherited or Hosted XML).
- Generates log files with errors and warnings.

## What YOU Do

Everything below is a manual step you perform.

---

### Step 1: Open Command Prompt on the App Tier

Navigate to the directory where you unzipped the Data Migration Tool.

### Step 2: Run Validation

**From the Azure DevOps Server Application Tier:**
```cmd
Migrator validate /collection:http://localhost/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS
```

**From a remote machine (with connectivity to the config DB):**
```cmd
Migrator validate /collection:http://yourserver/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS /connectionString:"Data Source=yourserver\SQLEXPRESS;Initial Catalog=AzureDevOps_Configuration;Integrated Security=True"
```

Replace:
- `DefaultCollection` with your collection name
- `yourcompany.onmicrosoft.com` with your Entra ID tenant domain
- `CUS` with your target Azure region code (see `approach/05-sizing-strategy.md`)

> **Important URL format notes:**
> - Azure DevOps Server 2022 uses `http://localhost/DefaultCollection` (no `/tfs` prefix, no `:8080` port).
> - Older versions (TFS/Azure DevOps Server 2019) may use `http://localhost:8080/tfs/DefaultCollection`.
> - Check your actual URL in the Azure DevOps Server Administration Console.

> **Important database name notes:**
> - Azure DevOps Server 2022 uses `AzureDevOps_` prefix (e.g., `AzureDevOps_Configuration`, `AzureDevOps_DefaultCollection`).
> - Older versions use `Tfs_` prefix (e.g., `Tfs_Configuration`, `Tfs_DefaultCollection`).
> - Verify actual names in SQL Server Management Studio.

### Step 3: Review Log Files

After validation completes, examine the generated logs:

| Log File | What It Contains |
|----------|-----------------|
| `DataMigrationTool.log` | **Main log** — validation errors and warnings. Search for `[Error` prefix. |
| `TryMatchOobProcesses.log` | Lists each project's target process model. Errors here explain why a project targets Hosted XML instead of Inherited. **These errors do NOT block migration.** |

**How to review `DataMigrationTool.log`:**
1. Search for `"Validation - Starting validation of project 1."` — each project is validated sequentially.
2. Scan through all projects looking for lines with `[Error...` prefix.
3. If no errors → your collection is ready. Move to Phase 2.
4. If there are errors → fix them (see below).

### Step 4: Fix Validation Errors (if any)

#### Process Template Errors (Most Common)

These occur from outdated templates or unsupported customizations.

**YOU do this:**

1. **Export process templates** using the `/SaveProcesses` flag:
   ```cmd
   Migrator validate /collection:http://localhost/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS /SaveProcesses
   ```
   This extracts XML into the log folder. Unzip and edit locally.

2. **Fix XML errors** based on what `DataMigrationTool.log` reports for each project.

3. **Common fixes:**
   - `witadmin changefield` — for field name issues (most common).
   - Remove or comment out `for` and `not` rules from process templates (supported in Services, but not during migration — add back after).
   - Run the [Configure Features Wizard](https://learn.microsoft.com/en-us/previous-versions/azure/devops/reference/upgrade/configure-features-after-upgrade) for projects on older templates.

4. **Apply fixes** back to Azure DevOps Server using `witadmin` commands. Microsoft provides a PowerShell script to automate this:
   - Download from: [Process Customization Scripts (GitHub)](https://github.com/Microsoft/process-customization-scripts)
   - Run: `.\conformproject.ps1 "<collection url>" "<project name>" "<process template folder>"`

5. **Re-run validation** after fixes:
   ```cmd
   Migrator validate /collection:http://localhost/DefaultCollection /tenantDomainName:yourcompany.onmicrosoft.com /region:CUS
   ```

6. **Repeat** steps 2-5 until all errors are resolved.

#### Other Validation Errors

See the [Resolve validation errors](https://learn.microsoft.com/en-us/azure/devops/migrate/migration-troubleshooting) page for a complete list of error numbers, descriptions, and resolutions.

### Step 5: Confirm Success

When the tool outputs **"All collection validations passed"**, you are ready for Phase 2.

> **Tip**: If you're unsure about specific errors, contact your DevOps Partner, Microsoft Consulting Services, or Microsoft Premier Support.

---

## Summary: Tool vs You

| Action | Who |
|--------|-----|
| Scan collection database | **Tool** |
| Generate log files | **Tool** |
| Determine process model per project | **Tool** |
| Run the `Migrator validate` command | **You** |
| Read and interpret log files | **You** |
| Fix process template XML | **You** |
| Run `witadmin` commands to apply fixes | **You** |
| Re-run validation until errors are gone | **You** |

---

## Automation

Scripts `scripts/00-collect-inputs.ps1` and `scripts/03-run-validate.ps1` automate the prerequisite checks and validation command respectively. See the main `README.md` for details.
