# Phase 3: Prepare Infrastructure

**Goal**: Detach the collection, generate/upload the data package, create storage, generate SAS token, finalize `migration.json`. This phase is **100% manual** — the tool does nothing here.

**Prerequisite**: Phase 2 completed. `migration.json` and `IdentityMapLog.csv` are reviewed.

> **Before starting**: Ensure you have filled in inputs #10, #13–15, #23, #26–31, #34–40 in [`human-inputs-checklist.md`](human-inputs-checklist.md). This phase requires the most preparation.

---

## All Steps Are Done By YOU

The Data Migration Tool is not used in this phase. Every action is manual.

---

## Step 1: Detach the Collection

> **This takes the collection OFFLINE.** Schedule a maintenance window and notify your team.

Detaching packages identity data from the configuration database into the collection, making it portable.

**Option A — Admin Console (recommended):**
- Azure DevOps Server Administration Console → Application Tier → Team Project Collections → Select your collection → **Detach Collection**

**Option B — Command Line:**
```cmd
& "C:\Program Files\Azure DevOps Server 2022\Tools\TfsConfig.exe" collection /detach /collectionName:DefaultCollection
```

> **PowerShell note**: Use `&` operator to run the executable. The path must be quoted if it contains spaces.

### Important Notes:
- The collection is **unavailable to all users** while detached.
- Keep it detached until migration completes.
- After you take a backup for migration, you **can** reattach for your team to continue working, but any changes made after the backup will NOT be in the migration.
- For **test runs**, you can use [offline detach](https://learn.microsoft.com/en-us/azure/devops/server/command-line/tfsconfig-cmd) to avoid downtime, but evaluate the trade-offs.

> **Critical**: The collection **MUST** be detached before generating the DACPAC. A DACPAC from an attached collection will be rejected during import with error **VS403250**. This applies to both dry-run and production migrations.

---

## Step 2: Generate the Data Package

### Method A: DACPAC (collections ≤ 150 GB)

> If `Migrator validate` warned about size, skip to Method B.

**YOU do this:**

1. **Install SqlPackage.exe** via the MSI Installer:
   - Download from: [SqlPackage release notes](https://learn.microsoft.com/en-us/sql/tools/sqlpackage/release-notes-sqlpackage)
   - Default install path: `%PROGRAMFILES%\Microsoft SQL Server\160\DAC\bin\SqlPackage.exe`

   > **Critical**: You MUST use the **.NET Framework version** (MSI Installer). Do NOT use the dotnet CLI or .zip (.NET 6) versions — they generate incompatible DACPACs.

2. **Check disk space:**
   - Temp directory (drive C:) needs space ≥ the largest table in the collection DB.
   - Save location needs space ≥ the total collection DB size.
   - Check table sizes in `DataMigrationTool.log` from validation.
   - If C: is too small, redirect: `SET TEMP=D:\temp`

3. **Generate the DACPAC:**
   ```cmd
   SqlPackage.exe /sourceconnectionstring:"Data Source=localhost\SQLEXPRESS;Initial Catalog=AzureDevOps_DefaultCollection;Integrated Security=True" /targetFile:C:\DACPAC\AzureDevOps_DefaultCollection.dacpac /action:extract /p:ExtractAllTableData=true /p:IgnoreUserLoginMappings=true /p:IgnorePermissions=true /p:Storage=Memory
   ```

   Replace:
   - `localhost\SQLEXPRESS` → your SQL Server instance (check if named instance or default)
   - `AzureDevOps_DefaultCollection` → your collection database name (may be `Tfs_DefaultCollection` on older versions)
   - `C:\DACPAC\AzureDevOps_DefaultCollection.dacpac` → your desired output path

   > **DACPAC filename**: The filename should match the database name (e.g., `AzureDevOps_DefaultCollection.dacpac` for database `AzureDevOps_DefaultCollection`).

   > **Tip**: Run on the SQL Server machine for fastest performance. Use an SSD if available.

   > **Note**: If you get connection errors with SqlPackage v161+, add `;Encrypt=False;TrustServerCertificate=True` to the connection string.

4. **Verify** the DACPAC file was created and has a reasonable size.

### Method B: SQL Azure VM (collections > 150 GB)

**YOU do this:**

1. **Provision a SQL Azure VM** in a [supported Azure region](../approach/05-sizing-strategy.md).
   - Use Windows Server 2019 or 2022 with SQL Server 2019.
   - Ensure the VM has sufficient storage for your database.

2. **Configure IP firewall exceptions** on the VM's Network Security Group:
   - Allow Azure DevOps Services IPs using Service Tags (`AzureDevOps`) or the [published IP list](https://learn.microsoft.com/en-us/azure/devops/migrate/migration-prepare-test-run).

3. **Backup the detached collection database** on-premises.

4. **Restore the database on the Azure VM:**
   - Copy the backup to the VM.
   - Restore using SSMS or T-SQL.

5. **Set database recovery to SIMPLE:**
   ```sql
   ALTER DATABASE [AzureDevOps_DefaultCollection] SET RECOVERY SIMPLE;
   ```

6. **Create a SQL login with TFSEXECROLE:**
   ```sql
   USE [AzureDevOps_DefaultCollection]
   CREATE LOGIN yourlogin WITH PASSWORD = 'YourStrongP@ssw0rd'
   CREATE USER yourlogin FOR LOGIN yourlogin WITH DEFAULT_SCHEMA=[dbo]
   EXEC sp_addrolemember @rolename='TFSEXECROLE', @membername='yourlogin'
   ```

7. **Enable SQL Server and Windows authentication mode** in SSMS (Server Properties → Security). Restart SQL Server if changed.

8. **Update `migration.json`:**
   - **Remove** the `DACPAC` field from the `Source.Files` object.
   - **Add** a `Properties` object with the connection string:
     ```json
     "Properties": {
         "ConnectionString": "Data Source={VM_Public_IP};Initial Catalog=Tfs_DefaultCollection;Integrated Security=False;User ID=yourlogin;Password=YourStrongP@ssw0rd;Encrypt=True;TrustServerCertificate=True"
     }
     ```

---

## Step 3: Create Azure Storage Container

> **Skip this step if using SQL Azure VM method** — you only need to upload the identity map.

**YOU do this:**

1. Create a **Storage Account** in the Azure Portal.
   - **Region must match** your target Azure DevOps Services region exactly.
   - Example: Migrating to CUS → Storage account must be in Central US.

2. Create a **Blob Container** inside the storage account.

3. **Upload files** to the container:
   - `DefaultCollection.dacpac` (your DACPAC file)
   - `IdentityMapLog.csv` (from Phase 2)

   > **Tip**: If DACPAC > 10 GB, use [AzCopy](https://learn.microsoft.com/en-us/azure/storage/common/storage-use-azcopy-v10) for multi-threaded upload.

---

## Step 4: Generate a SAS Token

**YOU do this:**

1. In the Azure Portal, navigate to your storage container.
2. Generate a **Shared Access Signature (SAS)** token with:
   - **Permissions**: Read, List only (nothing else).
   - **Expiry**: No more than **7 days** into the future.
   - **IP restrictions** (recommended): Restrict to Azure DevOps Services IPs.

3. Copy the SAS token (including the `?` prefix).

> **Security**: Treat the SAS key as a secret. It grants read/list access to everything in the container.

---

## Step 5: Complete import.json

**YOU do this:**

Fill in the remaining fields in `import.json` (generated by the `prepare` command in Phase 2):

| Field | Value |
|-------|-------|
| `Source.Location` | Full SAS URL: `https://<account>.blob.core.windows.net/<container>?sv=...` |
| `Source.Files.DACPAC` | Exact filename of the DACPAC (with `.dacpac` extension) |
| `Target.Name` | Organization name (e.g., `yourcompany-import`) |
| `ImportType` | `DryRun` for test run, `ProductionRun` for final |

Example completed `import.json` structure:
```json
{
    "Source": {
        "Type": "FileBasedImportSource",
        "Location": "https://yourstorageaccount.blob.core.windows.net/migration?sv=2022-11-02&ss=b&srt=co&sp=rl&se=...",
        "Files": {
            "DACPACFile": "AzureDevOps_DefaultCollection.dacpac"
        }
    },
    "Target": {
        "Type": "Production",
        "Name": "yourcompany-import"
    },
    "Properties": {
        "ImportType": "DryRun"
    }
}
```

> **Note**: The exact JSON structure is generated by the tool in Phase 2. The above is illustrative — use the actual generated file as your base.

> **Critical**: `Source.Location` is a **full SAS URL string** (not an object with a `SASToken` property). The format is `https://<account>.blob.core.windows.net/<container>?<sas-params>`. Make sure the `?` separator is present between the container name and the SAS parameters.

---

## Output of This Phase

- [ ] Collection is detached
- [ ] DACPAC generated and uploaded (or SQL Azure VM configured)
- [ ] Azure Storage Container created in correct region
- [ ] SAS token generated with Read+List permissions
- [ ] `import.json` fully completed
- [ ] `IdentityMapLog.csv` uploaded to storage container

---

## Summary: Tool vs You

| Action | Who |
|--------|-----|
| Detach the collection | **You** (Admin Console or TfsConfig) |
| Install SqlPackage.exe | **You** |
| Generate DACPAC | **You** (SqlPackage.exe) |
| Provision SQL Azure VM (if large collection) | **You** (Azure Portal) |
| Restore database on VM | **You** (SSMS) |
| Create storage account and container | **You** (Azure Portal) |
| Upload DACPAC and IdentityMapLog.csv | **You** (Azure Portal / AzCopy) |
| Generate SAS token | **You** (Azure Portal) |
| Complete import.json | **You** (text editor) |

---

## Automation

- `scripts/05-generate-dacpac.ps1` — Automates collection detach and DACPAC generation
- `scripts/06-upload-to-azure-storage.ps1` — Automates storage creation, upload, SAS token generation, and import.json update

See the main `README.md` for details.
