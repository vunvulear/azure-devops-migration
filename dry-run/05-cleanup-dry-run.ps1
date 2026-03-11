#Requires -Version 5.1
<#
.SYNOPSIS
    Guides cleanup of the dry-run organization (required before production or next test run).
.DESCRIPTION
    - Displays dry-run results summary
    - Provides instructions to delete the test org
    - Optionally attempts deletion via REST API
    - Waits for name release (up to 1 hour)
    - Cleans up local dry-run state
.NOTES
    Deleting the org MUST be done before:
    - Running another dry run (same org name)
    - Running the production migration
    The org name can take up to 1 hour to become available after deletion.
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json"),

    [Parameter(Mandatory = $false)]
    [string]$Pat,

    [switch]$SkipDeletion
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
    Write-Error "Dry-run state file not found. No dry run to clean up."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$dryRunDir = $state.dryRunDir
$dryRunOrgName = $state.dryRunOrgName
$dryRunOrgUrl = $state.dryRunOrgUrl

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Dry-Run Cleanup" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Organization:     $dryRunOrgUrl" -ForegroundColor Gray
Write-Host "  Import result:    $($state.importResult)" -ForegroundColor Gray
if ($state.validationResult) {
    Write-Host "  Validation:       $($state.validationResult)" -ForegroundColor Gray
}
Write-Host "  Dry-run outputs:  $dryRunDir" -ForegroundColor Gray
Write-Host ""

# ── Display Summary ─────────────────────────────────────────────────────────
$summaryPath = Join-Path $dryRunDir "dry-run-summary.txt"
if (Test-Path $summaryPath) {
    Write-Host "── Dry-Run Summary ──────────────────────────────────────────" -ForegroundColor DarkGray
    Get-Content $summaryPath | ForEach-Object { Write-Host "  $_" -ForegroundColor Gray }
    Write-Host "─────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
    Write-Host ""
}

# ── Delete the Organization ─────────────────────────────────────────────────
if (-not $SkipDeletion) {
    Write-Host "The dry-run organization MUST be deleted before:" -ForegroundColor Yellow
    Write-Host "  - Running another dry run" -ForegroundColor Gray
    Write-Host "  - Running the production migration" -ForegroundColor Gray
    Write-Host ""

    # Try API-based deletion
    if ([string]::IsNullOrWhiteSpace($Pat)) {
        Write-Host "  To delete via API, provide a PAT." -ForegroundColor Yellow
        Write-Host "  Create one at: $dryRunOrgUrl/_usersSettings/tokens" -ForegroundColor Gray
        Write-Host "  Scope: Organization - Read & Manage" -ForegroundColor Gray
        Write-Host ""

        $patChoice = Read-Host "Enter PAT to delete via API, or press Enter to delete manually"
        if (-not [string]::IsNullOrWhiteSpace($patChoice)) {
            $Pat = $patChoice
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Pat)) {
        # Attempt API deletion
        Write-Host ""
        Write-Host "Attempting to delete $dryRunOrgName via API..." -ForegroundColor Yellow

        $base64Auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$Pat"))
        $headers = @{
            Authorization  = "Basic $base64Auth"
            "Content-Type" = "application/json"
        }

        try {
            # Get the organization ID first
            $orgInfoUrl = "https://dev.azure.com/$dryRunOrgName/_apis/organization/overview?api-version=7.1-preview.1"
            $orgInfo = Invoke-RestMethod -Uri $orgInfoUrl -Headers $headers -TimeoutSec 30 -ErrorAction Stop
            $orgId = $orgInfo.id

            if ($orgId) {
                Write-Host "  Organization ID: $orgId" -ForegroundColor DarkGray

                # Delete the organization
                $deleteUrl = "https://dev.azure.com/$dryRunOrgName/_apis/organization/organizations/$($orgId)?api-version=7.1-preview.1"
                $null = Invoke-RestMethod -Uri $deleteUrl -Headers $headers -Method Delete -TimeoutSec 60

                Write-Host "  Organization deletion initiated." -ForegroundColor Green
                Write-Host "  The name '$dryRunOrgName' may take up to 1 hour to become available." -ForegroundColor Yellow
            } else {
                Write-Host "  Could not retrieve organization ID." -ForegroundColor Yellow
                Write-Host "  Delete manually (see below)." -ForegroundColor Yellow
            }
        } catch {
            $statusCode = $null
            if ($_.Exception.Response) {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }

            if ($statusCode -eq 404) {
                Write-Host "  Organization not found (may already be deleted)." -ForegroundColor Green
            } else {
                Write-Host "  API deletion failed: $($_.Exception.Message)" -ForegroundColor Yellow
                Write-Host "  Delete manually (see below)." -ForegroundColor Yellow
            }
        }
    }

    # Manual deletion instructions
    Write-Host ""
    Write-Host "── Manual Deletion Steps ────────────────────────────────────" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  1. Open: $dryRunOrgUrl" -ForegroundColor White
    Write-Host "  2. Go to: Organization Settings (bottom-left gear)" -ForegroundColor Gray
    Write-Host "  3. Click: Overview" -ForegroundColor Gray
    Write-Host "  4. Scroll down and click: Delete" -ForegroundColor Gray
    Write-Host "  5. Type the org name to confirm" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  After deletion:" -ForegroundColor Yellow
    Write-Host "    - Wait up to 1 hour for the name to be released" -ForegroundColor Gray
    Write-Host "    - The 28-day soft-delete recovery period applies" -ForegroundColor Gray
    Write-Host ""

    $null = Read-Host "Press Enter after the organization has been deleted (or to skip)"
} else {
    Write-Host "  Skipping deletion (-SkipDeletion flag set)." -ForegroundColor DarkGray
}

# ── Verify Deletion ─────────────────────────────────────────────────────────
Write-Host ""
Write-Host "Checking if organization still exists..." -ForegroundColor Yellow

$orgStillExists = $false
try {
    $null = Invoke-WebRequest -Uri $dryRunOrgUrl -Method Head -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
    $orgStillExists = $true
} catch {
    $statusCode = $null
    if ($_.Exception.Response) {
        $statusCode = [int]$_.Exception.Response.StatusCode
    }
    if ($statusCode -eq 404 -or $_.Exception.Message -match "404|Not Found") {
        $orgStillExists = $false
    } else {
        Write-Host "  Could not verify: $($_.Exception.Message)" -ForegroundColor DarkGray
    }
}

if ($orgStillExists) {
    Write-Host "  Organization still exists at $dryRunOrgUrl" -ForegroundColor Yellow
    Write-Host "  If you just deleted it, the name may take up to 1 hour to release." -ForegroundColor Yellow
    Write-Host "  Check again before running production migration." -ForegroundColor Yellow
} else {
    Write-Host "  Organization is no longer accessible. Deletion confirmed." -ForegroundColor Green
}

# ── Clean Up Local State ────────────────────────────────────────────────────
Write-Host ""
Write-Host "Local dry-run outputs preserved at: $dryRunDir" -ForegroundColor Gray
Write-Host "  (Keep these for reference. Safe to delete anytime.)" -ForegroundColor DarkGray

# Remove state file so next dry run starts fresh
if (Test-Path $stateFile) {
    Remove-Item $stateFile -Force
    Write-Host "  Dry-run state file cleaned up." -ForegroundColor DarkGray
}

# ── Next Steps ──────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Dry-Run Cleanup Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Next steps:" -ForegroundColor Yellow

if ($state.validationResult -eq "PASS") {
    Write-Host "    Ready for production migration:" -ForegroundColor Green
    Write-Host "      1. Verify the test org is fully deleted" -ForegroundColor Gray
    Write-Host "      2. Detach collection again (if reattached)" -ForegroundColor Gray
    Write-Host "      3. Generate fresh DACPAC: scripts\05-generate-dacpac.ps1 -SkipDetach" -ForegroundColor Gray
    Write-Host "      4. Upload fresh DACPAC:   scripts\06-upload-to-azure-storage.ps1" -ForegroundColor Gray
    Write-Host "      5. Run production import:  scripts\07-run-import.ps1 -ImportType ProductionRun" -ForegroundColor Gray
} else {
    Write-Host "    Dry-run had issues. Before production:" -ForegroundColor Yellow
    Write-Host "      1. Review: $dryRunDir\dry-run-summary.txt" -ForegroundColor Gray
    Write-Host "      2. Fix issues in on-prem / Entra ID / identity map" -ForegroundColor Gray
    Write-Host "      3. Re-run dry-run: dry-run\01-preflight-check.ps1" -ForegroundColor Gray
}
