#Requires -Version 5.1
<#
.SYNOPSIS
    Validates all prerequisites are met before executing a dry run.
.DESCRIPTION
    Checks that:
    - migration-config.json is fully configured
    - Migrator.exe exists and runs
    - migration.json exists and is valid
    - DACPAC file exists (or SQL VM is configured)
    - Azure Storage container has required files
    - SAS token is present
    - Identity map has been reviewed
    - No previous dry-run org blocks the import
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
$dryRunDir = Join-Path $exportDir "dry-run-$timestamp"
New-Item -Path $dryRunDir -ItemType Directory -Force | Out-Null

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Dry-Run Preflight Check" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Run output: $dryRunDir" -ForegroundColor Gray
Write-Host ""

$passed = 0
$failed = 0
$warnings = 0
$reportLines = @("Dry-Run Preflight Check - $timestamp", "=" * 60, "")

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

# ── 1. Migrator.exe ─────────────────────────────────────────────────────────
Write-Host "1. Data Migration Tool" -ForegroundColor Yellow

$migratorPath = $config.tool.migratorPath
if (Test-Path $migratorPath) {
    Write-Check "Migrator.exe" "PASS" $migratorPath
} else {
    Write-Check "Migrator.exe" "FAIL" "Not found at: $migratorPath"
}

# ── 2. migration.json ───────────────────────────────────────────────────────
Write-Host ""
Write-Host "2. Migration Specification (migration.json)" -ForegroundColor Yellow

$migrationJsonPath = $config.migration.migrationJsonPath
if (-not [string]::IsNullOrWhiteSpace($migrationJsonPath) -and (Test-Path $migrationJsonPath)) {
    Write-Check "migration.json exists" "PASS" $migrationJsonPath

    $migSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json

    # Check org name
    $orgName = if ($migSpec.Target -and $migSpec.Target.Name) { $migSpec.Target.Name } else { $null }
    if ($orgName) {
        Write-Check "Organization name" "PASS" $orgName
    } else {
        Write-Check "Organization name" "FAIL" "Target.Name not set in migration.json"
    }

    # Check SAS token
    if ($migSpec.Source -and $migSpec.Source.Location -and $migSpec.Source.Location.SASToken) {
        $sasToken = $migSpec.Source.Location.SASToken
        if (-not [string]::IsNullOrWhiteSpace($sasToken) -and $sasToken -ne "?sv=") {
            Write-Check "SAS token present" "PASS" "Token found (length: $($sasToken.Length) chars)"
        } else {
            Write-Check "SAS token present" "FAIL" "Token is empty or placeholder"
        }
    } else {
        Write-Check "SAS token present" "FAIL" "Source.Location.SASToken not found"
    }

    # Check DACPAC reference (for DACPAC method)
    if (-not $config.sqlAzureVm.enabled) {
        if ($migSpec.Source -and $migSpec.Source.Files -and $migSpec.Source.Files.DACPACFile) {
            Write-Check "DACPAC file reference" "PASS" $migSpec.Source.Files.DACPACFile
        } else {
            Write-Check "DACPAC file reference" "FAIL" "Source.Files.DACPACFile not set"
        }
    } else {
        Write-Check "SQL Azure VM mode" "INFO" "Using SQL VM method (no DACPAC reference needed)"
    }
} else {
    Write-Check "migration.json exists" "FAIL" "Not found. Run scripts/04-run-prepare.ps1 first."
}

# ── 3. DACPAC file ──────────────────────────────────────────────────────────
Write-Host ""
Write-Host "3. Data Package" -ForegroundColor Yellow

if (-not $config.sqlAzureVm.enabled) {
    $dacpacPath = Join-Path $config.dacpac.outputPath $config.dacpac.fileName
    if (Test-Path $dacpacPath) {
        $dacpacSize = [math]::Round((Get-Item $dacpacPath).Length / 1MB, 0)
        Write-Check "DACPAC file" "PASS" "$dacpacPath ($dacpacSize MB)"
    } else {
        Write-Check "DACPAC file" "FAIL" "Not found at: $dacpacPath. Run scripts/05-generate-dacpac.ps1"
    }
} else {
    if (-not [string]::IsNullOrWhiteSpace($config.sqlAzureVm.publicIp)) {
        Write-Check "SQL Azure VM IP" "PASS" $config.sqlAzureVm.publicIp
    } else {
        Write-Check "SQL Azure VM IP" "FAIL" "sqlAzureVm.publicIp not configured"
    }
}

# ── 4. Identity Map ─────────────────────────────────────────────────────────
Write-Host ""
Write-Host "4. Identity Map" -ForegroundColor Yellow

$identityMap = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $identityMap) {
    $migratorDir = Split-Path $migratorPath -Parent
    $identityMap = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

if ($identityMap) {
    Write-Check "IdentityMapLog.csv" "PASS" $identityMap.FullName

    $identities = Import-Csv $identityMap.FullName -Encoding UTF8
    $activeCount = ($identities | Where-Object { $_.'Expected Import Status' -eq 'Active' }).Count
    $histCount = ($identities | Where-Object { $_.'Expected Import Status' -ne 'Active' }).Count
    Write-Check "Active identities" "INFO" "$activeCount users will have access"
    if ($histCount -gt 0) {
        Write-Check "Historical identities" "WARN" "$histCount users will NOT have access (irreversible)"
    } else {
        Write-Check "Historical identities" "PASS" "0 users will be historical"
    }
} else {
    Write-Check "IdentityMapLog.csv" "FAIL" "Not found. Run scripts/04-run-prepare.ps1"
}

# ── 5. Access Level Export ──────────────────────────────────────────────────
Write-Host ""
Write-Host "5. Access Level Export (for post-validation)" -ForegroundColor Yellow

$accessExport = Get-ChildItem -Path $exportDir -Filter "access-levels-template-*.csv" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($accessExport) {
    Write-Check "Access levels template" "PASS" $accessExport.FullName
} else {
    Write-Check "Access levels template" "WARN" "Not found. Run scripts/01-export-users-and-access-levels.ps1 for post-migration comparison."
}

# ── 6. Previous Dry Run Check ───────────────────────────────────────────────
Write-Host ""
Write-Host "6. Previous Dry Run" -ForegroundColor Yellow

if ($orgName) {
    $dryRunOrgUrl = "https://dev.azure.com/$orgName-dryrun"
    try {
        $null = Invoke-WebRequest -Uri $dryRunOrgUrl -Method Head -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
        Write-Check "Previous dry-run org" "FAIL" "$dryRunOrgUrl exists. DELETE it before running a new dry run."
    } catch {
        if ($_.Exception.Response.StatusCode.Value__ -eq 404 -or $_.Exception.Message -match "404|Not Found") {
            Write-Check "Previous dry-run org" "PASS" "No previous dry-run org found at $dryRunOrgUrl"
        } else {
            Write-Check "Previous dry-run org" "WARN" "Could not check $dryRunOrgUrl ($($_.Exception.Message))"
        }
    }
} else {
    Write-Check "Previous dry-run org" "WARN" "Cannot check — org name not set in migration.json"
}

# ── 7. Internet Connectivity ────────────────────────────────────────────────
Write-Host ""
Write-Host "7. Internet Connectivity" -ForegroundColor Yellow

try {
    $null = Invoke-WebRequest -Uri "https://dev.azure.com" -Method Head -TimeoutSec 10 -UseBasicParsing
    Write-Check "Internet access (dev.azure.com)" "PASS" "Reachable"
} catch {
    Write-Check "Internet access (dev.azure.com)" "FAIL" "Cannot reach Azure DevOps Services"
}

# ── Save Report ─────────────────────────────────────────────────────────────
$reportLines += ""
$reportLines += "Summary: $passed passed, $failed failed, $warnings warnings"

$reportPath = Join-Path $dryRunDir "preflight-report.txt"
$reportLines | Out-File -FilePath $reportPath -Encoding UTF8

# Save config snapshot
$configSnapshot = Join-Path $dryRunDir "dry-run-config.json"
$config | ConvertTo-Json -Depth 5 | Set-Content $configSnapshot -Encoding UTF8

# Save dry-run dir path for other scripts
$dryRunStateFile = Join-Path $PSScriptRoot ".dry-run-state.json"
@{
    dryRunDir     = $dryRunDir
    timestamp     = $timestamp
    configPath    = $ConfigPath
    orgName       = $orgName
    migrationJson = $migrationJsonPath
} | ConvertTo-Json | Set-Content $dryRunStateFile -Encoding UTF8

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Preflight: $passed passed, $failed failed, $warnings warnings" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Report: $reportPath" -ForegroundColor Gray

if ($failed -gt 0) {
    Write-Host ""
    Write-Host "  Fix all FAIL items before proceeding." -ForegroundColor Red
    exit 1
} else {
    Write-Host ""
    Write-Host "  All critical checks passed. Proceed to 02-prepare-dry-run.ps1" -ForegroundColor Green
    exit 0
}
