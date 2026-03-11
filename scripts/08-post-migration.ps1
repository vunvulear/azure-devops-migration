#Requires -Version 5.1
<#
.SYNOPSIS
    Post-migration: validates the migrated org, restores access levels, and reports status.
.DESCRIPTION
    - Connects to the new Azure DevOps Services organization via REST API
    - Validates project count, repos, work items
    - Compares user access levels against the on-prem export
    - Bulk-updates access levels from the prepared access-levels CSV
    - Generates a post-migration validation report
.NOTES
    Corresponds to execution/phase-6-post-migration.md
    Requires: az CLI with azure-devops extension
      az extension add --name azure-devops
#>

param(
    [string]$ConfigPath = (Join-Path $(if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }) "migration-config.json"),

    [Parameter(Mandatory = $false)]
    [string]$AccessLevelsCsv,

    [Parameter(Mandatory = $false)]
    [string]$Pat,

    [switch]$ApplyAccessLevels,

    [switch]$SkipValidation
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$orgName = $config.azure.desiredOrgName
if ([string]::IsNullOrWhiteSpace($orgName)) {
    $orgName = $config.azure.temporaryImportOrgName
}
$orgUrl = "https://dev.azure.com/$orgName"
$exportDir = $config.export.outputPath
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Phase 6: Post-Migration Validation & Access Level Restore" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Organization: $orgUrl" -ForegroundColor Gray
Write-Host "  Export dir:   $exportDir" -ForegroundColor Gray
Write-Host ""

# ── Get PAT ─────────────────────────────────────────────────────────────────
if ([string]::IsNullOrWhiteSpace($Pat)) {
    Write-Host "  A Personal Access Token (PAT) is needed to connect to the new org." -ForegroundColor Yellow
    Write-Host "  Create one at: $orgUrl/_usersSettings/tokens" -ForegroundColor Gray
    Write-Host "  Required scopes: Full access (or Identity Read, Project Read, Work Item Read)" -ForegroundColor Gray
    Write-Host ""
    $securePat = Read-Host -Prompt "Enter PAT for $orgUrl" -AsSecureString
    $Pat = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePat)
    )
}

$base64Auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$Pat"))
$headers = @{
    Authorization  = "Basic $base64Auth"
    "Content-Type" = "application/json"
}

# ── 1. Validate Connectivity ───────────────────────────────────────────────
if (-not $SkipValidation) {
    Write-Host "1. Validating connectivity to $orgUrl..." -ForegroundColor Yellow

    try {
        $null = Invoke-RestMethod -Uri "$orgUrl/_apis/projects?`$top=1&api-version=7.1" -Headers $headers -TimeoutSec 30
        Write-Host "  Connected successfully." -ForegroundColor Green
    } catch {
        Write-Error "Cannot connect to $orgUrl. Check the PAT and org name.`nError: $($_.Exception.Message)"
    }

    # ── 2. Validate Projects ────────────────────────────────────────────────
    Write-Host ""
    Write-Host "2. Validating projects..." -ForegroundColor Yellow

    $projects = Invoke-RestMethod -Uri "$orgUrl/_apis/projects?`$top=1000&api-version=7.1" -Headers $headers
    $projectCount = $projects.count
    Write-Host "  Projects found: $projectCount" -ForegroundColor Green

    # Compare with pre-migration baseline if available
    $baselineFile = Get-ChildItem -Path $exportDir -Filter "pre-migration-baseline-*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $baseline = $null
    if ($baselineFile) {
        $baseline = Get-Content $baselineFile.FullName -Raw | ConvertFrom-Json
        Write-Host "  Using pre-migration baseline from: $($baselineFile.Name)" -ForegroundColor Gray
        $onPremProjectCount = $baseline.projects.Count
        Write-Host "  On-prem projects (baseline): $onPremProjectCount" -ForegroundColor Gray
        if ($projectCount -eq $onPremProjectCount) {
            Write-Host "  Project count MATCHES." -ForegroundColor Green
        } else {
            Write-Host "  WARNING: Project count mismatch! Cloud: $projectCount, Baseline: $onPremProjectCount" -ForegroundColor Yellow
        }
    } else {
        # Fallback: try querying on-prem directly
        $onPremProjectCount = $null
        try {
            $collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
            $onPremProjects = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?`$top=1000&api-version=5.0" -UseDefaultCredentials -TimeoutSec 10
            $onPremProjectCount = $onPremProjects.count
            Write-Host "  On-prem projects: $onPremProjectCount" -ForegroundColor Gray
            if ($projectCount -eq $onPremProjectCount) {
                Write-Host "  Project count MATCHES." -ForegroundColor Green
            } else {
                Write-Host "  WARNING: Project count mismatch! Cloud: $projectCount, On-prem: $onPremProjectCount" -ForegroundColor Yellow
            }
        } catch {
            Write-Host "  (No baseline found and cannot query on-prem. Run 09-pre-cutover-checks.ps1 before migration to capture baseline.)" -ForegroundColor DarkGray
        }
    }

    # List projects
    Write-Host ""
    Write-Host "  Cloud projects:" -ForegroundColor Gray
    foreach ($proj in $projects.value) {
        Write-Host "    - $($proj.name) (state: $($proj.state))" -ForegroundColor DarkGray
    }

    # ── 3. Validate Repos (sample) ─────────────────────────────────────────
    Write-Host ""
    Write-Host "3. Validating repositories (first 3 projects)..." -ForegroundColor Yellow

    $sampleProjects = $projects.value | Select-Object -First 3
    foreach ($proj in $sampleProjects) {
        try {
            $repos = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/git/repositories?api-version=7.1" -Headers $headers
            Write-Host "  $($proj.name): $($repos.count) Git repos" -ForegroundColor Gray
        } catch {
            Write-Host "  $($proj.name): Could not query repos - $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # ── 4. Validate Work Items (sample) ────────────────────────────────────
    Write-Host ""
    Write-Host "4. Validating work items (first 3 projects)..." -ForegroundColor Yellow

    foreach ($proj in $sampleProjects) {
        try {
            $wiqlBody = @{
                query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($proj.name)' ORDER BY [System.Id] DESC"
            } | ConvertTo-Json

            $wiResult = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/wit/wiql?`$top=1&api-version=7.1" -Headers $headers -Method Post -Body $wiqlBody
            $wiCount = if ($wiResult.workItems) { $wiResult.workItems.Count } else { 0 }
            Write-Host "  $($proj.name): work items accessible (sample query returned $wiCount)" -ForegroundColor Gray
        } catch {
            Write-Host "  $($proj.name): Could not query work items - $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # ── 5. Validate Build Definitions (sample) ─────────────────────────────
    Write-Host ""
    Write-Host "5. Validating build definitions (first 3 projects)..." -ForegroundColor Yellow

    foreach ($proj in $sampleProjects) {
        try {
            $builds = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/build/definitions?api-version=7.1" -Headers $headers
            Write-Host "  $($proj.name): $($builds.count) build definitions" -ForegroundColor Gray
        } catch {
            Write-Host "  $($proj.name): Could not query builds - $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

# ── 6. Get Current Cloud User Access Levels ─────────────────────────────────
Write-Host ""
Write-Host "6. Querying current cloud user access levels..." -ForegroundColor Yellow

$allCloudUsers = @()
$continuationToken = ""

do {
    $entUrl = "https://vsaex.dev.azure.com/$orgName/_apis/userentitlements?top=500&api-version=7.1-preview.3"
    if ($continuationToken) {
        $entUrl += "&continuationToken=$continuationToken"
    }
    try {
        $entResult = Invoke-RestMethod -Uri $entUrl -Headers $headers
        if ($entResult.members) {
            $allCloudUsers += $entResult.members
        }
        $continuationToken = $entResult.continuationToken
    } catch {
        Write-Host "  Warning: Could not query user entitlements: $($_.Exception.Message)" -ForegroundColor Yellow
        $continuationToken = $null
    }
} while ($continuationToken)

Write-Host "  Cloud users found: $($allCloudUsers.Count)" -ForegroundColor Green

# Summarize current access levels
$cloudSummary = $allCloudUsers | Group-Object { $_.accessLevel.accountLicenseType } | Sort-Object Count -Descending
Write-Host ""
Write-Host "  Current cloud access level distribution:" -ForegroundColor Gray
foreach ($group in $cloudSummary) {
    Write-Host "    $($group.Name): $($group.Count)" -ForegroundColor DarkGray
}

# Export cloud users
$cloudUsersCsvPath = Join-Path $exportDir "cloud-users-$timestamp.csv"
$cloudUsersExport = $allCloudUsers | ForEach-Object {
    [PSCustomObject]@{
        DisplayName   = $_.user.displayName
        PrincipalName = $_.user.principalName
        MailAddress   = $_.user.mailAddress
        AccessLevel   = $_.accessLevel.accountLicenseType
        LicenseSource = $_.accessLevel.licensingSource
        Status        = $_.accessLevel.status
    }
}
$cloudUsersExport | Export-Csv -Path $cloudUsersCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "  Cloud users exported to: $cloudUsersCsvPath" -ForegroundColor DarkGray

# ── 7. Compare and Restore Access Levels ────────────────────────────────────
Write-Host ""
Write-Host "7. Access level comparison and restore..." -ForegroundColor Yellow

# Find the access levels CSV
if (-not $AccessLevelsCsv) {
    $AccessLevelsCsv = Get-ChildItem -Path $exportDir -Filter "access-levels-template-*.csv" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($AccessLevelsCsv) {
        $AccessLevelsCsv = $AccessLevelsCsv.FullName
    }
}

if ($AccessLevelsCsv -and (Test-Path $AccessLevelsCsv)) {
    Write-Host "  Using access levels CSV: $AccessLevelsCsv" -ForegroundColor Gray

    $desiredLevels = Import-Csv -Path $AccessLevelsCsv -Encoding UTF8
    Write-Host "  Desired access levels loaded: $($desiredLevels.Count) entries" -ForegroundColor Gray

    # Build cloud user lookup
    $cloudUserLookup = @{}
    foreach ($cu in $allCloudUsers) {
        $email = $cu.user.principalName
        if ($email) {
            $cloudUserLookup[$email.ToLower()] = $cu
        }
    }

    $mismatches = @()
    $notFound = @()
    $alreadyCorrect = 0

    foreach ($desired in $desiredLevels) {
        $email = $desired.UserEmail.Trim().ToLower()
        if ($cloudUserLookup.ContainsKey($email)) {
            $currentLevel = $cloudUserLookup[$email].accessLevel.accountLicenseType
            $desiredLevel = $desired.AccessLevel.Trim().ToLower()

            if ($currentLevel.ToLower() -ne $desiredLevel) {
                $mismatches += [PSCustomObject]@{
                    UserEmail      = $desired.UserEmail
                    DisplayName    = $desired.DisplayName
                    CurrentLevel   = $currentLevel
                    DesiredLevel   = $desired.AccessLevel
                }
            } else {
                $alreadyCorrect++
            }
        } else {
            $notFound += [PSCustomObject]@{
                UserEmail   = $desired.UserEmail
                DisplayName = $desired.DisplayName
            }
        }
    }

    Write-Host ""
    Write-Host "  Comparison results:" -ForegroundColor Yellow
    Write-Host "    Already correct:  $alreadyCorrect" -ForegroundColor Green
    Write-Host "    Need update:      $($mismatches.Count)" -ForegroundColor $(if ($mismatches.Count -gt 0) { "Yellow" } else { "Green" })
    Write-Host "    Not found in org: $($notFound.Count)" -ForegroundColor $(if ($notFound.Count -gt 0) { "Yellow" } else { "Green" })

    if ($mismatches.Count -gt 0) {
        $mismatchCsvPath = Join-Path $exportDir "access-level-mismatches-$timestamp.csv"
        $mismatches | Export-Csv -Path $mismatchCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ""
        Write-Host "  Mismatches exported to: $mismatchCsvPath" -ForegroundColor Gray

        # Show first 10 mismatches
        Write-Host ""
        Write-Host "  First mismatches:" -ForegroundColor Gray
        $mismatches | Select-Object -First 10 | ForEach-Object {
            Write-Host "    $($_.UserEmail): $($_.CurrentLevel) -> $($_.DesiredLevel)" -ForegroundColor DarkGray
        }
        if ($mismatches.Count -gt 10) {
            Write-Host "    ... and $($mismatches.Count - 10) more" -ForegroundColor DarkGray
        }

        # Apply if requested
        if ($ApplyAccessLevels) {
            Write-Host ""
            Write-Host "  Applying access level corrections..." -ForegroundColor Yellow

            # Check if az CLI is available
            $azCliAvailable = $false
            try {
                $null = & az version 2>&1
                $azCliAvailable = $true
            } catch {
                $azCliAvailable = $false
            }

            if ($azCliAvailable) {
                # Login to az devops
                $env:AZURE_DEVOPS_EXT_PAT = $Pat
                $null = & az devops configure --defaults organization=$orgUrl 2>&1

                $updated = 0
                $updateFailed = 0

                foreach ($mm in $mismatches) {
                    try {
                        Write-Host "    Updating $($mm.UserEmail) to $($mm.DesiredLevel)..." -ForegroundColor Gray -NoNewline
                        $null = & az devops user update --user $mm.UserEmail --license-type $mm.DesiredLevel --org $orgUrl 2>&1
                        if ($LASTEXITCODE -eq 0) {
                            Write-Host " OK" -ForegroundColor Green
                            $updated++
                        } else {
                            Write-Host " FAILED (exit code: $LASTEXITCODE)" -ForegroundColor Red
                            $updateFailed++
                        }
                    } catch {
                        Write-Host " FAILED: $($_.Exception.Message)" -ForegroundColor Red
                        $updateFailed++
                    }
                }

                $env:AZURE_DEVOPS_EXT_PAT = $null
                Write-Host ""
                Write-Host "  Updated: $updated, Failed: $updateFailed" -ForegroundColor $(if ($updateFailed -eq 0) { "Green" } else { "Yellow" })
            } else {
                Write-Host "  az CLI not found. Install it and the azure-devops extension:" -ForegroundColor Red
                Write-Host "    az extension add --name azure-devops" -ForegroundColor Gray
                Write-Host "  Then re-run with -ApplyAccessLevels" -ForegroundColor Gray
            }
        } else {
            Write-Host ""
            Write-Host "  To apply corrections, re-run with: -ApplyAccessLevels" -ForegroundColor Yellow
            Write-Host "  Or manually update in: $orgUrl/_settings/users" -ForegroundColor Gray
        }
    }

    if ($notFound.Count -gt 0) {
        $notFoundCsvPath = Join-Path $exportDir "access-level-users-not-found-$timestamp.csv"
        $notFound | Export-Csv -Path $notFoundCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ""
        Write-Host "  Users not found in cloud org exported to: $notFoundCsvPath" -ForegroundColor Yellow
        Write-Host "  These users may need to sign in first before they appear." -ForegroundColor Gray
    }
} else {
    Write-Host "  No access-levels CSV found in $exportDir." -ForegroundColor Yellow
    Write-Host "  To bulk-update access levels, run 01-export-users-and-access-levels.ps1 first," -ForegroundColor Gray
    Write-Host "  edit the generated access-levels-template CSV, and re-run with -AccessLevelsCsv <path>" -ForegroundColor Gray
}

# ── 8. Generate Validation Report ───────────────────────────────────────────
Write-Host ""
Write-Host "8. Generating validation report..." -ForegroundColor Yellow

$reportPath = Join-Path $exportDir "post-migration-report-$timestamp.txt"
$reportLines = @(
    "============================================================"
    "  Post-Migration Validation Report"
    "  Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    "============================================================"
    ""
    "Organization: $orgUrl"
    "Cloud Projects: $projectCount"
    if ($onPremProjectCount) { "On-Prem Projects: $onPremProjectCount" }
    "Cloud Users: $($allCloudUsers.Count)"
    ""
    "Access Level Distribution:"
    ($cloudSummary | ForEach-Object { "  $($_.Name): $($_.Count)" })
    ""
    "============================================================"
    "  Remaining Manual Steps"
    "============================================================"
    ""
    "  [ ] Rename organization (if using temporary name)"
    "  [ ] Set up billing (Organization Settings > Billing)"
    "  [ ] Configure build agents (Organization Settings > Agent Pools)"
    "  [ ] Recreate service connections (per project)"
    "  [ ] Re-enter variable group secrets (per project)"
    "  [ ] Reinstall marketplace extensions"
    "  [ ] Fix GitHub connections (if applicable)"
    "  [ ] Update TFVC workspaces (if applicable)"
    "  [ ] Update Git remotes (all developers)"
    "  [ ] Update external integrations (webhooks, APIs)"
    "  [ ] Notify all teams"
    "  [ ] Plan on-prem decommission (after 2-4 week validation)"
    ""
    "  See: execution/phase-6-post-migration.md for full details."
)

$reportLines | Out-File -FilePath $reportPath -Encoding UTF8
Write-Host "  Report saved to: $reportPath" -ForegroundColor Green

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Post-Migration Script Complete" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Validation report: $reportPath" -ForegroundColor Gray
Write-Host "  Cloud users export: $cloudUsersCsvPath" -ForegroundColor Gray
Write-Host ""
Write-Host "  IMPORTANT remaining manual steps:" -ForegroundColor Yellow
Write-Host "    - Set up billing before end of month" -ForegroundColor Gray
Write-Host "    - Reconfigure build agents" -ForegroundColor Gray
Write-Host "    - Recreate service connections" -ForegroundColor Gray
Write-Host "    - Re-enter secrets in variable groups" -ForegroundColor Gray
Write-Host "    - Reinstall marketplace extensions" -ForegroundColor Gray
Write-Host "    - Notify teams and update Git remotes" -ForegroundColor Gray
Write-Host ""
Write-Host "  See execution/phase-6-post-migration.md for the full checklist." -ForegroundColor Gray
