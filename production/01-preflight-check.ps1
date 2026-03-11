#Requires -Version 5.1
<#
.SYNOPSIS
    Validates all prerequisites for a production migration, including dry-run completion.
.DESCRIPTION
    Performs every check from the dry-run preflight PLUS:
    - Confirms a dry run was completed and validated
    - Confirms the dry-run organization has been deleted
    - Confirms a SQL backup exists
    - Confirms maintenance window is active
    - Confirms rollback plan is reviewed
    - Confirms team notification was sent
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath`nEnsure scripts/migration-config.json exists and is configured."
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

# Resolve relative tool paths from project root
$projectRoot = Split-Path $PSScriptRoot -Parent
foreach ($prop in @('migratorPath','sqlPackagePath','tfsConfigPath')) {
    $val = $config.tool.$prop
    if ($val -and -not [System.IO.Path]::IsPathRooted($val)) {
        $config.tool.$prop = Join-Path $projectRoot $val
    }
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$exportDir = $config.export.outputPath
$prodDir = Join-Path $exportDir "production-$timestamp"
New-Item -Path $prodDir -ItemType Directory -Force | Out-Null

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  PRODUCTION Migration Preflight Check" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Run output: $prodDir" -ForegroundColor Gray
Write-Host ""

$passed = 0
$failed = 0
$warnings = 0
$reportLines = @("Production Preflight Check - $timestamp", "=" * 60, "")

function Write-Check {
    param([string]$Name, [string]$Status, [string]$Detail)
    $line = "[$Status] $Name"
    if ($Detail) { $line += " - $Detail" }
    $script:reportLines += $line

    switch ($Status) {
        "PASS" { Write-Host "  [PASS] " -ForegroundColor Green -NoNewline; $script:passed++ }
        "FAIL" { Write-Host "  [FAIL] " -ForegroundColor Red -NoNewline; $script:failed++ }
        "WARN" { Write-Host "  [WARN] " -ForegroundColor Yellow -NoNewline; $script:warnings++ }
        "INFO" { Write-Host "  [INFO] " -ForegroundColor Gray -NoNewline }
    }
    Write-Host "$Name" -NoNewline
    if ($Detail) { Write-Host " - $Detail" -ForegroundColor Gray } else { Write-Host "" }
}

# ══════════════════════════════════════════════════════════════════════════════
# SECTION A: TOOL & FILE CHECKS (same as dry-run)
# ══════════════════════════════════════════════════════════════════════════════

Write-Host "── A. Tools & Files ─────────────────────────────────────────" -ForegroundColor Yellow

# Migrator.exe
$migratorPath = $config.tool.migratorPath
if (Test-Path $migratorPath) {
    Write-Check "Migrator.exe" "PASS" $migratorPath
} else {
    Write-Check "Migrator.exe" "FAIL" "Not found at: $migratorPath"
}

# migration.json
$migrationJsonPath = $config.migration.migrationJsonPath
if (-not [string]::IsNullOrWhiteSpace($migrationJsonPath) -and (Test-Path $migrationJsonPath)) {
    Write-Check "migration.json" "PASS" $migrationJsonPath

    $migSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json
    $orgName = if ($migSpec.Target -and $migSpec.Target.Name) { $migSpec.Target.Name } else { $null }

    if ($orgName) {
        Write-Check "Organization name" "PASS" $orgName
    } else {
        Write-Check "Organization name" "FAIL" "Target.Name not set in migration.json"
    }

    # SAS token
    if ($migSpec.Source -and $migSpec.Source.Location -and $migSpec.Source.Location.SASToken) {
        $sasToken = $migSpec.Source.Location.SASToken
        if (-not [string]::IsNullOrWhiteSpace($sasToken) -and $sasToken.Length -gt 10) {
            Write-Check "SAS token present" "PASS" "Token found ($($sasToken.Length) chars)"
        } else {
            Write-Check "SAS token present" "FAIL" "Token is empty or placeholder"
        }
    } else {
        Write-Check "SAS token present" "FAIL" "Source.Location.SASToken not found"
    }
} else {
    Write-Check "migration.json" "FAIL" "Not found. Run scripts/04-run-prepare.ps1 first."
    $orgName = $null
}

# SqlPackage.exe
if (Test-Path $config.tool.sqlPackagePath) {
    Write-Check "SqlPackage.exe" "PASS" $config.tool.sqlPackagePath
} else {
    Write-Check "SqlPackage.exe" "FAIL" "Not found at: $($config.tool.sqlPackagePath)"
}

# Identity map
$identityMap = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $identityMap) {
    $migratorDir = Split-Path $migratorPath -Parent
    $identityMap = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if ($identityMap) {
    Write-Check "IdentityMapLog.csv" "PASS" $identityMap.FullName
    $identities = Import-Csv $identityMap.FullName -Encoding UTF8
    $activeCount = ($identities | Where-Object { $_.'Expected Import Status' -eq 'Active' }).Count
    $histCount = ($identities | Where-Object { $_.'Expected Import Status' -ne 'Active' }).Count
    Write-Check "Active identities" "INFO" "$activeCount users will have access"
    if ($histCount -gt 0) {
        Write-Check "Historical identities" "WARN" "$histCount users will NOT have access (irreversible)"
    }
} else {
    Write-Check "IdentityMapLog.csv" "FAIL" "Not found"
}

# ══════════════════════════════════════════════════════════════════════════════
# SECTION B: DRY-RUN VALIDATION
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "── B. Dry-Run Validation ────────────────────────────────────" -ForegroundColor Yellow

# Check for dry-run summary files
$dryRunSummaries = Get-ChildItem -Path $exportDir -Filter "dry-run-*" -Directory -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending

if ($dryRunSummaries) {
    $latestDryRun = $dryRunSummaries | Select-Object -First 1
    $summaryFile = Join-Path $latestDryRun.FullName "dry-run-summary.txt"

    if (Test-Path $summaryFile) {
        $summaryContent = Get-Content $summaryFile -Raw
        if ($summaryContent -match "PASS") {
            Write-Check "Dry-run completed" "PASS" "Found in $($latestDryRun.Name)"
        } else {
            Write-Check "Dry-run completed" "WARN" "Dry-run found but validation had issues. Review: $summaryFile"
        }
    } else {
        Write-Check "Dry-run completed" "WARN" "Dry-run folder found but no summary file"
    }
} else {
    Write-Check "Dry-run completed" "FAIL" "No dry-run output found in $exportDir. Run dry-run/ scripts first."
}

# Check that dry-run org is deleted
if ($orgName) {
    $dryRunOrgUrl = "https://dev.azure.com/$orgName"
    try {
        $null = Invoke-WebRequest -Uri "$dryRunOrgUrl-dryrun" -Method Head -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
        Write-Check "Dry-run org deleted" "FAIL" "$dryRunOrgUrl-dryrun still exists. DELETE it before production migration."
    } catch {
        $statusCode = $null
        if ($_.Exception.Response) { $statusCode = [int]$_.Exception.Response.StatusCode }
        if ($statusCode -eq 404 -or $_.Exception.Message -match "404|Not Found") {
            Write-Check "Dry-run org deleted" "PASS" "No dry-run org found at $dryRunOrgUrl-dryrun"
        } else {
            Write-Check "Dry-run org deleted" "WARN" "Could not verify: $($_.Exception.Message)"
        }
    }
}

# Check the production org name is available
if ($orgName) {
    try {
        $null = Invoke-WebRequest -Uri "https://dev.azure.com/$orgName" -Method Head -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
        Write-Check "Org name available" "FAIL" "https://dev.azure.com/$orgName already exists. Change org name or delete existing."
    } catch {
        $statusCode = $null
        if ($_.Exception.Response) { $statusCode = [int]$_.Exception.Response.StatusCode }
        if ($statusCode -eq 404 -or $_.Exception.Message -match "404|Not Found") {
            Write-Check "Org name available" "PASS" "$orgName is available"
        } else {
            Write-Check "Org name available" "WARN" "Could not verify: $($_.Exception.Message)"
        }
    }
}

# ══════════════════════════════════════════════════════════════════════════════
# SECTION C: SQL & ON-PREM READINESS
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "── C. SQL & On-Prem Readiness ──────────────────────────────" -ForegroundColor Yellow

# SQL connectivity
$sqlInstance = $config.environment.sqlServerInstance
$collectionDb = $config.environment.collectionDatabaseName
try {
    $sqlConn = New-Object System.Data.SqlClient.SqlConnection(
        "Data Source=$sqlInstance;Initial Catalog=$collectionDb;Integrated Security=True;TrustServerCertificate=True;Connect Timeout=10"
    )
    $sqlConn.Open()
    Write-Check "SQL Server connectivity" "PASS" "$collectionDb on $sqlInstance"

    # DB size
    $sizeCmd = $sqlConn.CreateCommand()
    $sizeCmd.CommandText = "SELECT CAST(SUM(size) * 8.0 / 1024 / 1024 AS DECIMAL(10,2)) FROM sys.database_files"
    $dbSizeGB = $sizeCmd.ExecuteScalar()
    Write-Check "Collection DB size" "INFO" "$dbSizeGB GB"

    $sqlConn.Close()
} catch {
    Write-Check "SQL Server connectivity" "FAIL" $_.Exception.Message
}

# Disk space for DACPAC
$dacpacDrive = Split-Path $config.dacpac.outputPath -Qualifier
try {
    $driveInfo = Get-PSDrive ($dacpacDrive.TrimEnd(':'))
    $freeGB = [math]::Round($driveInfo.Free / 1GB, 2)
    if ($freeGB -gt 50) {
        Write-Check "Disk space ($dacpacDrive)" "PASS" "$freeGB GB free"
    } else {
        Write-Check "Disk space ($dacpacDrive)" "WARN" "Only $freeGB GB free. Ensure this is larger than the collection DB."
    }
} catch {
    Write-Check "Disk space ($dacpacDrive)" "WARN" "Could not check"
}

# Azure DevOps Server reachable (collection should still be attached for now)
$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
try {
    $null = Invoke-WebRequest -Uri "$collectionUrl/_apis/projectcollections?api-version=5.0" -UseDefaultCredentials -TimeoutSec 10 -UseBasicParsing
    Write-Check "Collection online" "PASS" "Collection is still attached and reachable"
} catch {
    Write-Check "Collection online" "WARN" "Collection not reachable. It may already be detached."
}

# Internet
try {
    $null = Invoke-WebRequest -Uri "https://dev.azure.com" -Method Head -TimeoutSec 10 -UseBasicParsing
    Write-Check "Internet (dev.azure.com)" "PASS" "Reachable"
} catch {
    Write-Check "Internet (dev.azure.com)" "FAIL" "Cannot reach Azure DevOps Services"
}

# ══════════════════════════════════════════════════════════════════════════════
# SECTION D: POST-MIGRATION READINESS
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "── D. Post-Migration Readiness ─────────────────────────────" -ForegroundColor Yellow

# Access level CSV
$accessExport = Get-ChildItem -Path $exportDir -Filter "access-levels-template-*.csv" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($accessExport) {
    Write-Check "Access levels CSV" "PASS" $accessExport.FullName
} else {
    Write-Check "Access levels CSV" "WARN" "Not found. Needed for access level restoration."
}

# Azure subscription
if (-not [string]::IsNullOrWhiteSpace($config.azure.subscriptionId)) {
    Write-Check "Azure subscription ID" "PASS" $config.azure.subscriptionId
} else {
    Write-Check "Azure subscription ID" "WARN" "Not set. Needed for billing setup after migration."
}

# ══════════════════════════════════════════════════════════════════════════════
# SECTION E: HUMAN CONFIRMATIONS
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "── E. Human Confirmations ──────────────────────────────────" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Answer the following questions:" -ForegroundColor White
Write-Host ""

$confirmations = @(
    @{ Question = "Is the maintenance window active now?"; Key = "maintenanceWindow" },
    @{ Question = "Has the team been notified about the migration?"; Key = "teamNotified" },
    @{ Question = "Has a SQL backup been taken?"; Key = "sqlBackup" },
    @{ Question = "Has the rollback plan been reviewed?"; Key = "rollbackReviewed" },
    @{ Question = "Are service connections, secrets, and extensions documented?"; Key = "postMigDocsReady" }
)

$confirmResults = @{}
foreach ($c in $confirmations) {
    $answer = Read-Host "  $($c.Question) (yes/no)"
    $confirmResults[$c.Key] = ($answer -eq "yes")

    if ($answer -eq "yes") {
        Write-Check $c.Question "PASS" "Confirmed"
    } else {
        Write-Check $c.Question "FAIL" "Not confirmed"
    }
}

# ── Save Report & State ────────────────────────────────────────────────────
$reportLines += ""
$reportLines += "Summary: $passed passed, $failed failed, $warnings warnings"

$reportPath = Join-Path $prodDir "preflight-report.txt"
$reportLines | Out-File -FilePath $reportPath -Encoding UTF8

$configSnapshot = Join-Path $prodDir "production-config.json"
$config | ConvertTo-Json -Depth 5 | Set-Content $configSnapshot -Encoding UTF8

# Save state for subsequent scripts
$stateFile = Join-Path $PSScriptRoot ".production-state.json"
@{
    prodDir            = $prodDir
    timestamp          = $timestamp
    configPath         = $ConfigPath
    orgName            = $orgName
    migrationJson      = $migrationJsonPath
    confirmations      = $confirmResults
    preflightPassed    = $passed
    preflightFailed    = $failed
    preflightWarnings  = $warnings
} | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Preflight: $passed passed, $failed failed, $warnings warnings" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Report: $reportPath" -ForegroundColor Gray

if ($failed -gt 0) {
    Write-Host ""
    Write-Host "  CANNOT PROCEED. Fix all FAIL items first." -ForegroundColor Red
    Write-Host "  Re-run this script after fixing." -ForegroundColor Red
    exit 1
} else {
    Write-Host ""
    Write-Host "  All critical checks passed. Proceed to 02-prepare-production.ps1" -ForegroundColor Green
    exit 0
}
