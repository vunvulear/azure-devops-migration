#Requires -Version 5.1
<#
.SYNOPSIS
    Executes the dry-run migration and polls until the test organization is available.
.DESCRIPTION
    - Runs Migrator import with the DryRun migration spec
    - An Entra ID sign-in window will appear (interactive)
    - After queuing, polls the test org URL every 30 seconds until accessible
    - Records the import result and timing
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json"),
    [int]$PollIntervalSeconds = 30,
    [int]$MaxPollMinutes = 120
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

# ── Load Dry-Run State ──────────────────────────────────────────────────────
$stateFile = Join-Path $PSScriptRoot ".dry-run-state.json"
if (-not (Test-Path $stateFile)) {
    Write-Error "Dry-run state file not found. Run 01-preflight-check.ps1 and 02-prepare-dry-run.ps1 first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$dryRunDir = $state.dryRunDir
$dryRunOrgName = $state.dryRunOrgName
$dryRunOrgUrl = $state.dryRunOrgUrl

$migratorPath = $config.tool.migratorPath
$migrationJsonPath = $config.migration.migrationJsonPath

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Execute Dry-Run Migration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Migrator:        $migratorPath" -ForegroundColor Gray
Write-Host "  migration.json:  $migrationJsonPath" -ForegroundColor Gray
Write-Host "  Target org:      $dryRunOrgName" -ForegroundColor Gray
Write-Host "  Target URL:      $dryRunOrgUrl" -ForegroundColor Gray
Write-Host ""

# ── Confirm ─────────────────────────────────────────────────────────────────
Write-Host "  This will queue a TEST migration (DryRun)." -ForegroundColor Yellow
Write-Host "  An Entra ID sign-in window will appear." -ForegroundColor Yellow
Write-Host "  Sign in with: $($config.identity.organizationOwnerAccount)" -ForegroundColor Yellow
Write-Host ""

$confirm = Read-Host "Proceed with dry-run import? (yes/no)"
if ($confirm -ne "yes") {
    Write-Host "  Aborted." -ForegroundColor Yellow
    exit 1
}

# ── Verify ImportType ───────────────────────────────────────────────────────
$migSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json
if (-not $migSpec.Properties -or $migSpec.Properties.ImportType -ne "DryRun") {
    Write-Host "  Forcing ImportType to DryRun..." -ForegroundColor Yellow
    if (-not $migSpec.Properties) {
        $migSpec | Add-Member -NotePropertyName "Properties" -NotePropertyValue ([PSCustomObject]@{ ImportType = "DryRun" }) -Force
    } else {
        $migSpec.Properties.ImportType = "DryRun"
    }
    $migSpec | ConvertTo-Json -Depth 10 | Set-Content $migrationJsonPath -Encoding UTF8
}

# ── Execute Import ──────────────────────────────────────────────────────────
Write-Host ""
Write-Host "Running Migrator import (DryRun)..." -ForegroundColor Yellow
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

if ($importExitCode -ne 0) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  Import FAILED" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Common causes:" -ForegroundColor Yellow
    Write-Host "    - Invalid or expired SAS token" -ForegroundColor Gray
    Write-Host "    - Organization name already taken" -ForegroundColor Gray
    Write-Host "    - Previous dry-run org not deleted" -ForegroundColor Gray
    Write-Host "    - 'Restrict org creation' policy blocking import user" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  See: https://learn.microsoft.com/azure/devops/migrate/migration-troubleshooting" -ForegroundColor Gray

    # Save failure to state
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
Write-Host "  Polling $dryRunOrgUrl every $PollIntervalSeconds seconds..." -ForegroundColor Yellow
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
        $response = Invoke-WebRequest -Uri "$dryRunOrgUrl/_apis/projects?`$top=1&api-version=7.1" -Method Get -TimeoutSec 15 -UseBasicParsing -ErrorAction Stop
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
    Write-Host "  Dry-Run Organization is AVAILABLE!" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  URL:        $dryRunOrgUrl" -ForegroundColor White
    Write-Host "  Wait time:  $($totalWait.ToString('hh\:mm\:ss'))" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  Next: Run 04-validate-dry-run.ps1" -ForegroundColor Yellow

    $state | Add-Member -NotePropertyName "importResult" -NotePropertyValue "SUCCESS" -Force
    $state | Add-Member -NotePropertyName "orgAvailable" -NotePropertyValue $true -Force
} else {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  Polling timed out after $MaxPollMinutes minutes" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  The org may still be migrating. Check manually:" -ForegroundColor Gray
    Write-Host "    $dryRunOrgUrl" -ForegroundColor White
    Write-Host "  Or check your email for a completion notification." -ForegroundColor Gray
    Write-Host ""
    Write-Host "  You can still run 04-validate-dry-run.ps1 once the org is ready." -ForegroundColor Gray

    $state | Add-Member -NotePropertyName "importResult" -NotePropertyValue "QUEUED_TIMEOUT" -Force
    $state | Add-Member -NotePropertyName "orgAvailable" -NotePropertyValue $false -Force
}

# Save state
$state | Add-Member -NotePropertyName "importExitCode" -NotePropertyValue $importExitCode -Force
$state | Add-Member -NotePropertyName "importTime" -NotePropertyValue (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Force
$state | Add-Member -NotePropertyName "importDuration" -NotePropertyValue $importDuration.ToString('hh\:mm\:ss') -Force
$state | Add-Member -NotePropertyName "pollWaitTime" -NotePropertyValue $totalWait.ToString('hh\:mm\:ss') -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8
