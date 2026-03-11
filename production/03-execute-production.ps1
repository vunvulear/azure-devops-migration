#Requires -Version 5.1
<#
.SYNOPSIS
    Executes the production migration with multi-layer safety gates.
.DESCRIPTION
    - Verifies migration.json is set to ProductionRun
    - Requires typed 'PRODUCTION' confirmation
    - Runs Migrator import (Entra ID sign-in window appears)
    - Polls the new org URL until accessible
    - Records all timings and results
.NOTES
    THIS IS PERMANENT. The resulting organization cannot be undone without Microsoft Support.
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json"),
    [int]$PollIntervalSeconds = 30,
    [int]$MaxPollMinutes = 180
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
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

# ── Load Production State ───────────────────────────────────────────────────
$stateFile = Join-Path $PSScriptRoot ".production-state.json"
if (-not (Test-Path $stateFile)) {
    Write-Error "Production state file not found. Run 01-preflight-check.ps1 and 02-prepare-production.ps1 first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$orgName = $state.orgName

$migratorPath = $config.tool.migratorPath
$migrationJsonPath = $config.migration.migrationJsonPath
$orgUrl = "https://dev.azure.com/$orgName"

Write-Host "============================================================" -ForegroundColor Red
Write-Host "  ██████  ██████   ██████  ██████  ██    ██  ██████ ████████" -ForegroundColor Red
Write-Host "  ██   ██ ██   ██ ██    ██ ██   ██ ██    ██ ██         ██   " -ForegroundColor Red
Write-Host "  ██████  ██████  ██    ██ ██   ██ ██    ██ ██         ██   " -ForegroundColor Red
Write-Host "  ██      ██   ██ ██    ██ ██   ██ ██    ██ ██         ██   " -ForegroundColor Red
Write-Host "  ██      ██   ██  ██████  ██████   ██████   ██████    ██   " -ForegroundColor Red
Write-Host "============================================================" -ForegroundColor Red
Write-Host ""
Write-Host "  Migrator:        $migratorPath" -ForegroundColor Gray
Write-Host "  migration.json:  $migrationJsonPath" -ForegroundColor Gray
Write-Host "  Target org:      $orgUrl" -ForegroundColor Gray
Write-Host "  Org owner:       $($config.identity.organizationOwnerAccount)" -ForegroundColor Gray
Write-Host ""

# ── Verify migration.json ──────────────────────────────────────────────────
$migSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json

$importType = if ($migSpec.Properties -and $migSpec.Properties.ImportType) { $migSpec.Properties.ImportType } else { $null }
if ($importType -ne "ProductionRun") {
    Write-Error "migration.json ImportType is '$importType', expected 'ProductionRun'.`nRun 02-prepare-production.ps1 first."
}

$specOrgName = if ($migSpec.Target -and $migSpec.Target.Name) { $migSpec.Target.Name } else { "(not set)" }
Write-Host "  ImportType:      ProductionRun" -ForegroundColor Red
Write-Host "  Organization:    $specOrgName" -ForegroundColor Red
Write-Host ""

# ── Safety Gate 1: Checklist ────────────────────────────────────────────────
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Red
Write-Host "  PRE-MIGRATION CHECKLIST" -ForegroundColor Red
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Red
Write-Host ""
Write-Host "  Verify ALL of the following:" -ForegroundColor Yellow
Write-Host ""
Write-Host "    [?] Dry run completed and validated successfully" -ForegroundColor White
Write-Host "    [?] Dry-run organization DELETED" -ForegroundColor White
Write-Host "    [?] Collection is DETACHED on-premises" -ForegroundColor White
Write-Host "    [?] Fresh DACPAC generated and uploaded" -ForegroundColor White
Write-Host "    [?] SAS token is fresh (not expired)" -ForegroundColor White
Write-Host "    [?] Organization name is correct: $specOrgName" -ForegroundColor White
Write-Host "    [?] SQL backup of collection database taken" -ForegroundColor White
Write-Host "    [?] Maintenance window is active" -ForegroundColor White
Write-Host "    [?] Rollback plan is reviewed and ready" -ForegroundColor White
Write-Host "    [?] Team has been notified of the downtime" -ForegroundColor White
Write-Host ""

# ── Safety Gate 2: Typed confirmation ───────────────────────────────────────
Write-Host "  THIS ACTION IS PERMANENT AND IRREVERSIBLE." -ForegroundColor Red
Write-Host ""
$confirm1 = Read-Host "  Type 'PRODUCTION' to confirm you want to proceed"
if ($confirm1 -ne "PRODUCTION") {
    Write-Host ""
    Write-Host "  Aborted. Production migration cancelled." -ForegroundColor Yellow
    exit 1
}

# ── Safety Gate 3: Organization name confirmation ───────────────────────────
Write-Host ""
$confirm2 = Read-Host "  Type the organization name '$specOrgName' to double-confirm"
if ($confirm2 -ne $specOrgName) {
    Write-Host ""
    Write-Host "  Aborted. Organization name mismatch." -ForegroundColor Yellow
    exit 1
}

# ── Execute Import ──────────────────────────────────────────────────────────
Write-Host ""
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
Write-Host "  EXECUTING PRODUCTION IMPORT" -ForegroundColor Yellow
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
Write-Host ""
Write-Host "  An Entra ID sign-in window will appear." -ForegroundColor Yellow
Write-Host "  Sign in with: $($config.identity.organizationOwnerAccount)" -ForegroundColor Yellow
Write-Host "  This user becomes the PERMANENT organization owner." -ForegroundColor Yellow
Write-Host ""
Write-Host "─────────────────────────────────────────────────────────────" -ForegroundColor DarkGray

$cmdArgs = @(
    "import",
    "/importFile:`"$migrationJsonPath`""
)

$importStartTime = Get-Date

& $migratorPath @cmdArgs

$importExitCode = $LASTEXITCODE
$importDuration = (Get-Date) - $importStartTime

Write-Host "─────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  Import duration: $($importDuration.ToString('hh\:mm\:ss'))" -ForegroundColor Gray
Write-Host "  Exit code:       $importExitCode" -ForegroundColor $(if ($importExitCode -eq 0) { "Green" } else { "Red" })

# ── Handle Failure ──────────────────────────────────────────────────────────
if ($importExitCode -ne 0) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  PRODUCTION IMPORT FAILED" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Common causes:" -ForegroundColor Yellow
    Write-Host "    - Invalid or expired SAS token" -ForegroundColor Gray
    Write-Host "    - Organization name already taken" -ForegroundColor Gray
    Write-Host "    - Previous dry-run org not deleted" -ForegroundColor Gray
    Write-Host "    - 'Restrict org creation' policy blocking import user" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  ROLLBACK OPTIONS:" -ForegroundColor Red
    Write-Host "    1. Reattach collection on-premises:" -ForegroundColor Gray
    Write-Host "       TfsConfig collection /attach /collectionDb:$($config.environment.collectionDatabaseName)" -ForegroundColor White
    Write-Host "    2. Contact Microsoft: https://aka.ms/AzureDevOpsImportSupport" -ForegroundColor Gray
    Write-Host "    3. See: approach/06-rollback-plan.md" -ForegroundColor Gray

    $state | Add-Member -NotePropertyName "importResult" -NotePropertyValue "FAILED" -Force
    $state | Add-Member -NotePropertyName "importExitCode" -NotePropertyValue $importExitCode -Force
    $state | Add-Member -NotePropertyName "importTime" -NotePropertyValue (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Force
    $state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

    exit $importExitCode
}

# ── Poll for Organization Availability ──────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Import Queued Successfully" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Migration is running server-side." -ForegroundColor Gray
Write-Host "  Polling $orgUrl every $PollIntervalSeconds seconds..." -ForegroundColor Yellow
Write-Host "  (Max wait: $MaxPollMinutes minutes. Press Ctrl+C to stop polling.)" -ForegroundColor DarkGray
Write-Host ""

$pollStart = Get-Date
$maxPollEnd = $pollStart.AddMinutes($MaxPollMinutes)
$orgAvailable = $false
$pollCount = 0

while (-not $orgAvailable -and (Get-Date) -lt $maxPollEnd) {
    $pollCount++
    $elapsed = ((Get-Date) - $pollStart).ToString('hh\:mm\:ss')

    try {
        $response = Invoke-WebRequest -Uri "$orgUrl/_apis/projects?`$top=1&api-version=7.1" -Method Get -TimeoutSec 15 -UseBasicParsing -ErrorAction Stop
        if ($response.StatusCode -eq 200) {
            $orgAvailable = $true
        }
    } catch {
        $statusCode = $null
        if ($_.Exception.Response) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }

        if ($statusCode -eq 200) {
            $orgAvailable = $true
        } else {
            $statusText = if ($statusCode) { "HTTP $statusCode" } else { "Not reachable" }
            Write-Host "  [$elapsed] Poll #$pollCount - $statusText (waiting...)" -ForegroundColor DarkGray
        }
    }

    if (-not $orgAvailable) {
        Start-Sleep -Seconds $PollIntervalSeconds
    }
}

$totalWait = (Get-Date) - $pollStart

if ($orgAvailable) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  PRODUCTION ORGANIZATION IS AVAILABLE!" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  URL:        $orgUrl" -ForegroundColor White
    Write-Host "  Wait time:  $($totalWait.ToString('hh\:mm\:ss'))" -ForegroundColor Gray

    $state | Add-Member -NotePropertyName "importResult" -NotePropertyValue "SUCCESS" -Force
    $state | Add-Member -NotePropertyName "orgAvailable" -NotePropertyValue $true -Force
} else {
    Write-Host ""
    Write-Host "  Polling timed out after $MaxPollMinutes minutes." -ForegroundColor Yellow
    Write-Host "  The org may still be migrating. Check: $orgUrl" -ForegroundColor Gray
    Write-Host "  Or check email for a completion notification." -ForegroundColor Gray

    $state | Add-Member -NotePropertyName "importResult" -NotePropertyValue "QUEUED_TIMEOUT" -Force
    $state | Add-Member -NotePropertyName "orgAvailable" -NotePropertyValue $false -Force
}

# Save state
$state | Add-Member -NotePropertyName "importExitCode" -NotePropertyValue $importExitCode -Force
$state | Add-Member -NotePropertyName "importTime" -NotePropertyValue (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Force
$state | Add-Member -NotePropertyName "importDuration" -NotePropertyValue $importDuration.ToString('hh\:mm\:ss') -Force
$state | Add-Member -NotePropertyName "pollWaitTime" -NotePropertyValue $totalWait.ToString('hh\:mm\:ss') -Force
$state | Add-Member -NotePropertyName "orgUrl" -NotePropertyValue $orgUrl -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

Write-Host ""
Write-Host "  Next: Run 04-validate-production.ps1" -ForegroundColor Yellow
