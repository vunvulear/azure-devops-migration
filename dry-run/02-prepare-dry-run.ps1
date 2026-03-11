#Requires -Version 5.1
<#
.SYNOPSIS
    Prepares migration.json for a dry run by setting ImportType=DryRun and validating the spec.
.DESCRIPTION
    - Reads migration.json from the configured path
    - Creates a working copy specifically for the dry run
    - Sets ImportType to DryRun
    - Validates all required fields are present
    - Saves the dry-run copy to the dry-run output folder
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

# ── Load Dry-Run State ──────────────────────────────────────────────────────
$stateFile = Join-Path $PSScriptRoot ".dry-run-state.json"
if (-not (Test-Path $stateFile)) {
    Write-Error "Dry-run state file not found. Run 01-preflight-check.ps1 first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$dryRunDir = $state.dryRunDir

if (-not (Test-Path $dryRunDir)) {
    Write-Error "Dry-run output directory not found: $dryRunDir`nRun 01-preflight-check.ps1 first."
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Prepare Dry-Run Migration Spec" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Dry-run dir: $dryRunDir" -ForegroundColor Gray
Write-Host ""

# ── Read Source migration.json ──────────────────────────────────────────────
$sourceMigrationJson = $config.migration.migrationJsonPath
if ([string]::IsNullOrWhiteSpace($sourceMigrationJson) -or -not (Test-Path $sourceMigrationJson)) {
    Write-Error "migration.json not found at: $sourceMigrationJson`nRun scripts/04-run-prepare.ps1 first."
}

Write-Host "1. Reading source migration.json..." -ForegroundColor Yellow
Write-Host "   $sourceMigrationJson" -ForegroundColor Gray

$migSpec = Get-Content $sourceMigrationJson -Raw | ConvertFrom-Json

# ── Set ImportType to DryRun ────────────────────────────────────────────────
Write-Host ""
Write-Host "2. Setting ImportType to DryRun..." -ForegroundColor Yellow

$previousType = $null
if ($migSpec.Properties -and $migSpec.Properties.ImportType) {
    $previousType = $migSpec.Properties.ImportType
}

if (-not $migSpec.Properties) {
    $migSpec | Add-Member -NotePropertyName "Properties" -NotePropertyValue ([PSCustomObject]@{ ImportType = "DryRun" }) -Force
} else {
    $migSpec.Properties.ImportType = "DryRun"
}

if ($previousType -and $previousType -ne "DryRun") {
    Write-Host "   Changed: $previousType -> DryRun" -ForegroundColor Yellow
} else {
    Write-Host "   ImportType: DryRun (confirmed)" -ForegroundColor Green
}

# ── Display and Validate Migration Spec ─────────────────────────────────────
Write-Host ""
Write-Host "3. Validating migration spec..." -ForegroundColor Yellow

$orgName = if ($migSpec.Target -and $migSpec.Target.Name) { $migSpec.Target.Name } else { $null }
$dryRunOrgName = if ($orgName) { "$orgName-dryrun" } else { $null }

$validationErrors = @()

# Organization name
if ($orgName) {
    Write-Host "   Organization name: $orgName" -ForegroundColor Gray
    Write-Host "   Dry-run org URL:   https://dev.azure.com/$dryRunOrgName" -ForegroundColor Gray
} else {
    $validationErrors += "Target.Name is not set"
    Write-Host "   [FAIL] Organization name not set" -ForegroundColor Red
}

# Source type
$sourceType = if ($migSpec.Source -and $migSpec.Source.Type) { $migSpec.Source.Type } else { "unknown" }
Write-Host "   Source type:       $sourceType" -ForegroundColor Gray

# SAS token
$hasSas = $false
if ($migSpec.Source -and $migSpec.Source.Location -and $migSpec.Source.Location.SASToken) {
    $sasToken = $migSpec.Source.Location.SASToken
    if (-not [string]::IsNullOrWhiteSpace($sasToken) -and $sasToken.Length -gt 10) {
        Write-Host "   SAS token:         present ($($sasToken.Length) chars)" -ForegroundColor Gray
        $hasSas = $true
    } else {
        $validationErrors += "SAS token is empty or too short"
        Write-Host "   [FAIL] SAS token is empty or invalid" -ForegroundColor Red
    }
} else {
    $validationErrors += "SAS token not found in migration spec"
    Write-Host "   [FAIL] SAS token not found" -ForegroundColor Red
}

# DACPAC or SQL VM
if (-not $config.sqlAzureVm.enabled) {
    if ($migSpec.Source -and $migSpec.Source.Files -and $migSpec.Source.Files.DACPACFile) {
        Write-Host "   DACPAC file:       $($migSpec.Source.Files.DACPACFile)" -ForegroundColor Gray
    } else {
        $validationErrors += "DACPAC file reference not set"
        Write-Host "   [FAIL] DACPAC file reference not set" -ForegroundColor Red
    }
} else {
    Write-Host "   Method:            SQL Azure VM" -ForegroundColor Gray
}

Write-Host "   Import type:       $($migSpec.Properties.ImportType)" -ForegroundColor Green

if ($validationErrors.Count -gt 0) {
    Write-Host ""
    Write-Host "   Validation FAILED:" -ForegroundColor Red
    foreach ($err in $validationErrors) {
        Write-Host "     - $err" -ForegroundColor Red
    }
    exit 1
}

# ── Save Dry-Run Copy ───────────────────────────────────────────────────────
Write-Host ""
Write-Host "4. Saving dry-run migration spec..." -ForegroundColor Yellow

$dryRunMigrationJson = Join-Path $dryRunDir "migration-dryrun.json"
$migSpec | ConvertTo-Json -Depth 10 | Set-Content $dryRunMigrationJson -Encoding UTF8
Write-Host "   Saved: $dryRunMigrationJson" -ForegroundColor Green

# Also update the source migration.json to DryRun
$migSpec | ConvertTo-Json -Depth 10 | Set-Content $sourceMigrationJson -Encoding UTF8
Write-Host "   Updated source: $sourceMigrationJson" -ForegroundColor DarkGray

# Update state
$state | Add-Member -NotePropertyName "dryRunMigrationJson" -NotePropertyValue $dryRunMigrationJson -Force
$state | Add-Member -NotePropertyName "dryRunOrgName" -NotePropertyValue $dryRunOrgName -Force
$state | Add-Member -NotePropertyName "dryRunOrgUrl" -NotePropertyValue "https://dev.azure.com/$dryRunOrgName" -Force
$state | Add-Member -NotePropertyName "hasSas" -NotePropertyValue $hasSas -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Dry-Run Preparation Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  migration.json is configured for DryRun." -ForegroundColor Gray
Write-Host "  Target org:   $dryRunOrgName" -ForegroundColor Gray
Write-Host "  Target URL:   https://dev.azure.com/$dryRunOrgName" -ForegroundColor Gray
Write-Host ""
Write-Host "  Next: Run 03-execute-dry-run.ps1" -ForegroundColor Yellow
Write-Host "  An Entra ID sign-in window will appear during import." -ForegroundColor Gray
Write-Host "  Sign in with: $($config.identity.organizationOwnerAccount)" -ForegroundColor Gray
