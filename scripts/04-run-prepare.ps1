#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the Data Migration Tool's prepare command to generate migration.json and IdentityMapLog.csv.
.DESCRIPTION
    Executes Migrator prepare which:
    - Re-validates the collection
    - Scans all identities and matches them against Entra ID
    - Generates migration.json (migration spec) and IdentityMapLog.csv (identity map)
    Requires internet access (connects to Microsoft Entra ID).
    An interactive sign-in window will appear.
.NOTES
    Corresponds to execution/phase-2-prepare.md
    Run AFTER 03-run-validate.ps1 passes and 02-ensure-entra-users.ps1 confirms all users exist.
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json"),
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
    Write-Error "Migrator.exe not found at: $migratorPath"
}

$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
$tenantDomain = $config.azure.entraIdTenantDomain
$region = $config.azure.targetRegion

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Phase 2: Generate Migration Files (Prepare)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Migrator:   $migratorPath" -ForegroundColor Gray
Write-Host "  Collection: $collectionUrl" -ForegroundColor Gray
Write-Host "  Tenant:     $tenantDomain" -ForegroundColor Gray
Write-Host "  Region:     $region" -ForegroundColor Gray
Write-Host ""
Write-Host "  IMPORTANT: An Entra ID sign-in window will appear." -ForegroundColor Yellow
Write-Host "  Sign in with: $($config.identity.entraIdSignInAccount)" -ForegroundColor Yellow
Write-Host "  This account must have read access to all users in the tenant." -ForegroundColor Yellow
Write-Host ""

# ── Confirm ─────────────────────────────────────────────────────────────────
$confirm = Read-Host "Have you completed 02-ensure-entra-users.ps1 and confirmed all users exist? (yes/no)"
if ($confirm -notin @("yes","y")) {
    Write-Host ""
    Write-Host "  Aborted. Run 02-ensure-entra-users.ps1 first." -ForegroundColor Red
    Write-Host "  Missing users will become HISTORICAL (irreversible, no access)." -ForegroundColor Red
    exit 1
}

# ── Build Command Arguments ─────────────────────────────────────────────────
$cmdArgs = @(
    "prepare",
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
}

Write-Host ""
Write-Host "  Command:" -ForegroundColor DarkGray
Write-Host "    $migratorPath $($cmdArgs -join ' ')" -ForegroundColor DarkGray
Write-Host ""

# ── Execute Prepare ─────────────────────────────────────────────────────────
Write-Host "Running prepare..." -ForegroundColor Yellow
Write-Host "-------------------------------------------------------------" -ForegroundColor DarkGray

$t1 = Get-Date
& $migratorPath $cmdArgs
$exitCode = $LASTEXITCODE
$t2 = Get-Date

Write-Host "-------------------------------------------------------------" -ForegroundColor DarkGray
Write-Host ""
$mins = [math]::Round(($t2 - $t1).TotalMinutes, 1)
Write-Host "  Duration:  $mins minutes" -ForegroundColor Gray
if ($exitCode -eq 0) { Write-Host "  Exit code: $exitCode (SUCCESS)" -ForegroundColor Green }
else { Write-Host "  Exit code: $exitCode (FAILED)" -ForegroundColor Red }

# ── Check for Generated Files ───────────────────────────────────────────────
$migratorDir = Split-Path $migratorPath -Parent

$migrationJson = Get-ChildItem -Path $migratorDir -Filter "import.json" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $migrationJson) {
    $migrationJson = Get-ChildItem -Path $migratorDir -Filter "migration.json" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
$identityMap = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1

Write-Host ""
if ($migrationJson) {
    Write-Host "  migration.json found: $($migrationJson.FullName)" -ForegroundColor Green

    # Store path in config for later scripts
    $config.migration.migrationJsonPath = $migrationJson.FullName
    $config | ConvertTo-Json -Depth 5 | Set-Content $ConfigPath -Encoding UTF8
    Write-Host "  (Path saved to migration-config.json)" -ForegroundColor DarkGray

    # Copy to export dir for backup
    $exportCopy = Join-Path $config.export.outputPath "migration.json"
    Copy-Item $migrationJson.FullName -Destination $exportCopy -Force
    Write-Host "  Backup copy: $exportCopy" -ForegroundColor DarkGray
} else {
    Write-Host "  migration.json NOT found. Check the Migrator output directory." -ForegroundColor Red
}

if ($identityMap) {
    Write-Host "  IdentityMapLog.csv found: $($identityMap.FullName)" -ForegroundColor Green

    # Copy to export dir
    $exportCopy = Join-Path $config.export.outputPath "IdentityMapLog.csv"
    Copy-Item $identityMap.FullName -Destination $exportCopy -Force
    Write-Host "  Backup copy: $exportCopy" -ForegroundColor DarkGray

    # Analyze the identity map
    $identities = Import-Csv $identityMap.FullName -Encoding UTF8
    $activeCount = ($identities | Where-Object { $_.'Expected Import Status' -eq 'Active' }).Count
    $historicalCount = ($identities | Where-Object { $_.'Expected Import Status' -ne 'Active' }).Count

    Write-Host ""
    Write-Host "  Identity Map Summary:" -ForegroundColor Yellow
    Write-Host "    Active (will have access):      $activeCount" -ForegroundColor Green
    Write-Host "    Historical (NO access):          $historicalCount" -ForegroundColor $(if ($historicalCount -gt 0) { "Yellow" } else { "Green" })

    if ($historicalCount -gt 0) {
        Write-Host ""
        Write-Host "  WARNING: $historicalCount identities will be imported as Historical." -ForegroundColor Yellow
        Write-Host "  This is IRREVERSIBLE. Review IdentityMapLog.csv carefully." -ForegroundColor Yellow
        Write-Host "  If any should be Active, fix Entra ID and re-run prepare." -ForegroundColor Yellow
    }
} else {
    Write-Host "  IdentityMapLog.csv NOT found. Check the Migrator output directory." -ForegroundColor Red
}

# ── Next Steps ──────────────────────────────────────────────────────────────
Write-Host ""
if ($exitCode -eq 0) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Prepare COMPLETE." -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Next steps:" -ForegroundColor Yellow
    Write-Host "    1. REVIEW IdentityMapLog.csv (Active vs Historical)" -ForegroundColor Gray
    Write-Host "    2. Fill in organization name in migration.json" -ForegroundColor Gray
    Write-Host "    3. Run 05-generate-dacpac.ps1" -ForegroundColor Gray
} else {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  Prepare FAILED. Check logs and re-run." -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
}

exit $exitCode
