#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the Data Migration Tool's import command (dry-run or production).
.DESCRIPTION
    Executes Migrator import which queues the migration to Azure DevOps Services.
    An interactive Entra ID sign-in window will appear — the signed-in user becomes the org owner.
    Supports both DryRun (test) and ProductionRun modes.
.NOTES
    Corresponds to execution/phase-4-test-run.md and execution/phase-5-production-run.md
    Requires internet access.
#>

param(
    [string]$ConfigPath = (Join-Path $(if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }) "migration-config.json"),

    [Parameter(Mandatory = $false)]
    [ValidateSet("DryRun", "ProductionRun")]
    [string]$ImportType,

    [Parameter(Mandatory = $false)]
    [string]$MigrationJsonPath
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

# Resolve relative tool paths from project root (one level up from scripts/)
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }
$projectRoot = Split-Path $scriptDir -Parent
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

# Determine migration.json path
if (-not $MigrationJsonPath) {
    $MigrationJsonPath = $config.migration.migrationJsonPath
}
if ([string]::IsNullOrWhiteSpace($MigrationJsonPath) -or -not (Test-Path $MigrationJsonPath)) {
    Write-Error "migration.json not found at: $MigrationJsonPath`nSet migration.migrationJsonPath in config or pass -MigrationJsonPath"
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Run Migration Import" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Migrator:        $migratorPath" -ForegroundColor Gray
Write-Host "  migration.json:  $MigrationJsonPath" -ForegroundColor Gray
Write-Host ""

# ── Read and validate migration.json ────────────────────────────────────────
$migrationSpec = Get-Content $MigrationJsonPath -Raw | ConvertFrom-Json

# Determine or override ImportType
$currentImportType = $null
if ($migrationSpec.Properties -and $migrationSpec.Properties.ImportType) {
    $currentImportType = $migrationSpec.Properties.ImportType
}

if ($ImportType) {
    # Override the ImportType in the file
    if ($currentImportType -ne $ImportType) {
        Write-Host "  Updating ImportType: $currentImportType -> $ImportType" -ForegroundColor Yellow
        if (-not $migrationSpec.Properties) {
            $migrationSpec | Add-Member -NotePropertyName "Properties" -NotePropertyValue ([PSCustomObject]@{ ImportType = $ImportType }) -Force
        } else {
            $migrationSpec.Properties.ImportType = $ImportType
        }
        $migrationSpec | ConvertTo-Json -Depth 10 | Set-Content $MigrationJsonPath -Encoding UTF8
        $currentImportType = $ImportType
    }
} elseif (-not $currentImportType) {
    Write-Error "ImportType not set in migration.json and -ImportType not specified.`nUse: -ImportType DryRun  or  -ImportType ProductionRun"
}

$orgName = if ($migrationSpec.Target -and $migrationSpec.Target.Name) { $migrationSpec.Target.Name } else { "(not set)" }

Write-Host "  Import Type:     $currentImportType" -ForegroundColor $(if ($currentImportType -eq "ProductionRun") { "Red" } else { "Yellow" })
Write-Host "  Organization:    $orgName" -ForegroundColor Gray
Write-Host "  Org Owner:       $($config.identity.organizationOwnerAccount)" -ForegroundColor Gray
Write-Host ""

# ── Safety Checks ───────────────────────────────────────────────────────────
if ($currentImportType -eq "ProductionRun") {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  PRODUCTION MIGRATION" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  This is a PERMANENT migration. The resulting organization" -ForegroundColor Red
    Write-Host "  cannot be undone without Microsoft Support intervention." -ForegroundColor Red
    Write-Host ""
    Write-Host "  Checklist:" -ForegroundColor Yellow
    Write-Host "    - [ ] Test run (DryRun) completed and validated" -ForegroundColor Gray
    Write-Host "    - [ ] Test run organization DELETED" -ForegroundColor Gray
    Write-Host "    - [ ] Fresh DACPAC generated from detached collection" -ForegroundColor Gray
    Write-Host "    - [ ] SAS token is valid (not expired)" -ForegroundColor Gray
    Write-Host "    - [ ] Organization name is correct: $orgName" -ForegroundColor Gray
    Write-Host "    - [ ] SQL backup taken for rollback" -ForegroundColor Gray
    Write-Host "    - [ ] Maintenance window is active" -ForegroundColor Gray
    Write-Host "    - [ ] Team has been notified" -ForegroundColor Gray
    Write-Host ""

    $prodConfirm = Read-Host "Type 'PRODUCTION' to confirm production migration"
    if ($prodConfirm -ne "PRODUCTION") {
        Write-Host ""
        Write-Host "  Aborted. Production migration cancelled." -ForegroundColor Yellow
        exit 1
    }
} else {
    # DryRun checks
    Write-Host "  This is a TEST RUN (DryRun)." -ForegroundColor Yellow
    Write-Host "  The test organization will auto-delete after 45 days." -ForegroundColor Gray
    Write-Host ""

    $dryRunConfirm = Read-Host "Proceed with test run? (yes/no)"
    if ($dryRunConfirm -notin @("yes","y")) {
        Write-Host "  Aborted." -ForegroundColor Yellow
        exit 1
    }
}

# ── Run Import ──────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "Running import..." -ForegroundColor Yellow
Write-Host "  An Entra ID sign-in window will appear." -ForegroundColor Yellow
Write-Host "  Sign in with: $($config.identity.organizationOwnerAccount)" -ForegroundColor Yellow
Write-Host "  This user becomes the ORGANIZATION OWNER." -ForegroundColor Yellow
Write-Host "-------------------------------------------------------------" -ForegroundColor DarkGray

$cmdArgs = @(
    "import",
    "/importFile:`"$MigrationJsonPath`""
)

Write-Host ""
Write-Host "  Command:" -ForegroundColor DarkGray
Write-Host "    $migratorPath $($cmdArgs -join ' ')" -ForegroundColor DarkGray
Write-Host ""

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

# ── Post-Import Guidance ────────────────────────────────────────────────────
Write-Host ""
if ($exitCode -eq 0) {
    $orgUrl = "https://dev.azure.com/$orgName"
    if ($currentImportType -eq "DryRun") {
        $orgUrl = "https://dev.azure.com/$orgName-dryrun"
    }

    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Import Queued Successfully" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Migration has been QUEUED. It is now running server-side." -ForegroundColor Gray
    Write-Host ""
    Write-Host "  Check status:" -ForegroundColor Yellow
    Write-Host "    URL:   $orgUrl" -ForegroundColor White
    Write-Host "    Email: Check inbox of $($config.identity.organizationOwnerAccount)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  The org should be accessible in ~5-10 minutes." -ForegroundColor Gray
    Write-Host "  Full migration may take longer depending on collection size." -ForegroundColor Gray

    if ($currentImportType -eq "DryRun") {
        Write-Host ""
        Write-Host "  After validation:" -ForegroundColor Yellow
        Write-Host "    - If OK:     Delete test org, then re-run with -ImportType ProductionRun" -ForegroundColor Gray
        Write-Host "    - If issues: Fix, re-prepare if needed, re-run test" -ForegroundColor Gray
    } else {
        Write-Host ""
        Write-Host "  After validation:" -ForegroundColor Yellow
        Write-Host "    Run 08-post-migration.ps1 to restore access levels and validate." -ForegroundColor Gray
    }
} else {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  Import FAILED" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Common causes:" -ForegroundColor Yellow
    Write-Host "    - Invalid or expired SAS token" -ForegroundColor Gray
    Write-Host "    - Organization name already taken" -ForegroundColor Gray
    Write-Host "    - Previous test run org not deleted" -ForegroundColor Gray
    Write-Host "    - 'Restrict org creation' policy blocking the import user" -ForegroundColor Gray
    Write-Host "    - DACPAC corruption or upload issue" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  See: https://learn.microsoft.com/azure/devops/migrate/migration-troubleshooting" -ForegroundColor Gray

    if ($currentImportType -eq "ProductionRun") {
        Write-Host ""
        Write-Host "  For production failures:" -ForegroundColor Red
        Write-Host "    - You can REATTACH the collection on-premises (see approach/06-rollback-plan.md)" -ForegroundColor Gray
        Write-Host "    - Contact Microsoft: https://aka.ms/AzureDevOpsImportSupport" -ForegroundColor Gray
    }
}

exit $exitCode
