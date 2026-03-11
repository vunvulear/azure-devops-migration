#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the Data Migration Tool's validate command against your collection.
.DESCRIPTION
    Reads migration-config.json and executes Migrator validate with the correct parameters.
    Optionally exports process templates with /SaveProcesses.
.NOTES
    Corresponds to execution/phase-1-validate.md
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json"),
    [switch]$SaveProcesses,
    [switch]$UseRemoteConnection
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

# Resolve relative tool paths from project root (one level up from scripts/)
$projectRoot = Split-Path $PSScriptRoot -Parent
foreach ($prop in @('migratorPath','sqlPackagePath','tfsConfigPath')) {
    $val = $config.tool.$prop
    if ($val -and -not [System.IO.Path]::IsPathRooted($val)) {
        $config.tool.$prop = Join-Path $projectRoot $val
    }
}

$migratorPath = $config.tool.migratorPath
if (-not (Test-Path $migratorPath)) {
    Write-Error "Migrator.exe not found at: $migratorPath`nUpdate tool.migratorPath in migration-config.json"
}

$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
$tenantDomain = $config.azure.entraIdTenantDomain
$region = $config.azure.targetRegion

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Phase 1: Validate Collection" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Migrator:   $migratorPath" -ForegroundColor Gray
Write-Host "  Collection: $collectionUrl" -ForegroundColor Gray
Write-Host "  Tenant:     $tenantDomain" -ForegroundColor Gray
Write-Host "  Region:     $region" -ForegroundColor Gray
Write-Host ""

# ── Build Command Arguments ─────────────────────────────────────────────────
$cmdArgs = @(
    "validate",
    "/collection:$collectionUrl",
    "/tenantDomainName:$tenantDomain",
    "/region:$region"
)

if ($UseRemoteConnection) {
    $base = "Data Source=$($config.environment.sqlServerInstance);Initial Catalog=$($config.environment.configurationDatabaseName)"
    if ($config.sqlAuth -and $config.sqlAuth.mode -eq 'SqlAuthentication') {
        $connString = "$base;User Id=$($config.sqlAuth.username);Password=$($config.sqlAuth.password)"
    } else {
        $connString = "$base;Integrated Security=True"
    }
    $cmdArgs += "/connectionString:`"$connString`""
    Write-Host "  Mode: Remote (using connectionString)" -ForegroundColor Yellow
} else {
    Write-Host "  Mode: Local (running on Application Tier)" -ForegroundColor Yellow
}

if ($SaveProcesses) {
    $cmdArgs += "/SaveProcesses"
    Write-Host "  Saving process templates: Yes" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "  Command:" -ForegroundColor DarkGray
Write-Host "    $migratorPath $($cmdArgs -join ' ')" -ForegroundColor DarkGray
Write-Host ""

# ── Execute Validation ──────────────────────────────────────────────────────
Write-Host "Running validation..." -ForegroundColor Yellow
Write-Host "-------------------------------------------------------------" -ForegroundColor DarkGray

$t1 = Get-Date
& $migratorPath $cmdArgs
$ec = $LASTEXITCODE
$t2 = Get-Date

Write-Host "-------------------------------------------------------------" -ForegroundColor DarkGray
Write-Host ""
$mins = [math]::Round(($t2 - $t1).TotalMinutes, 1)
Write-Host "  Duration:  $mins minutes" -ForegroundColor Gray
if ($ec -eq 0) { Write-Host "  Exit code: $ec (SUCCESS)" -ForegroundColor Green }
else { Write-Host "  Exit code: $ec (FAILED)" -ForegroundColor Red }

# ── Check for Log Files ─────────────────────────────────────────────────────
$migratorDir = Split-Path $migratorPath -Parent
$logFiles = Get-ChildItem -Path $migratorDir -Filter "*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending

if ($logFiles) {
    Write-Host ""
    Write-Host "  Log files found:" -ForegroundColor Yellow
    foreach ($log in $logFiles | Select-Object -First 5) {
        Write-Host "    $($log.FullName)" -ForegroundColor Gray
    }

    # Search for errors in the main log
    $mainLog = $logFiles | Where-Object { $_.Name -eq "DataMigrationTool.log" } | Select-Object -First 1
    if ($mainLog) {
        $errorLines = Get-Content $mainLog.FullName | Where-Object { $_ -match "\[Error" }
        if ($errorLines) {
            Write-Host ""
            Write-Host "  ERRORS FOUND in DataMigrationTool.log:" -ForegroundColor Red
            foreach ($line in $errorLines | Select-Object -First 20) {
                Write-Host "    $line" -ForegroundColor Red
            }
            if ($errorLines.Count -gt 20) {
                Write-Host "    ... and $($errorLines.Count - 20) more errors. Check the full log." -ForegroundColor Red
            }
        } else {
            Write-Host ""
            Write-Host "  No errors found in DataMigrationTool.log." -ForegroundColor Green
        }

        # Check process model log
        $processLog = $logFiles | Where-Object { $_.Name -eq "TryMatchOobProcesses.log" } | Select-Object -First 1
        if ($processLog) {
            Write-Host ""
            Write-Host "  Process template log: $($processLog.FullName)" -ForegroundColor Gray
            Write-Host "  (Errors here explain Hosted XML targeting but do NOT block migration)" -ForegroundColor DarkGray
        }
    }
}

# ── Next Steps ──────────────────────────────────────────────────────────────
Write-Host ""
if ($ec -eq 0) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Validation PASSED. Proceed to 04-run-prepare.ps1" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
} else {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  Validation FAILED. Fix errors and re-run." -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Common fixes:" -ForegroundColor Yellow
    Write-Host "    - Process template issues: re-run with -SaveProcesses, fix XML, apply with witadmin" -ForegroundColor Gray
    Write-Host "    - Field issues: witadmin changefield" -ForegroundColor Gray
    Write-Host "    - See: https://learn.microsoft.com/azure/devops/migrate/migration-troubleshooting" -ForegroundColor Gray
}

exit $ec
