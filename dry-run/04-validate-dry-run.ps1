#Requires -Version 5.1
<#
.SYNOPSIS
    Validates the dry-run organization by checking projects, repos, work items, users, and builds.
.DESCRIPTION
    Connects to the dry-run Azure DevOps Services organization and performs automated validation:
    - Project count comparison with on-prem (if available)
    - Git repository listing per project
    - Work item sample queries
    - Build definition counts
    - User and access level inventory
    - Generates a validation report with pass/fail/warn results
.NOTES
    Requires a PAT for the dry-run organization (create at org/_usersSettings/tokens).
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json"),

    [Parameter(Mandatory = $false)]
    [string]$Pat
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
    Write-Error "Dry-run state file not found. Run previous scripts first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$dryRunDir = $state.dryRunDir
$dryRunOrgName = $state.dryRunOrgName
$dryRunOrgUrl = $state.dryRunOrgUrl

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Validate Dry-Run Organization" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Organization: $dryRunOrgUrl" -ForegroundColor Gray
Write-Host "  Report dir:   $dryRunDir" -ForegroundColor Gray
Write-Host ""

# ── Get PAT ─────────────────────────────────────────────────────────────────
if ([string]::IsNullOrWhiteSpace($Pat)) {
    Write-Host "  A Personal Access Token (PAT) is needed for the dry-run org." -ForegroundColor Yellow
    Write-Host "  Create one at: $dryRunOrgUrl/_usersSettings/tokens" -ForegroundColor Gray
    Write-Host "  Scopes: Full access (or Project Read, Code Read, Work Item Read)" -ForegroundColor Gray
    Write-Host ""
    $securePat = Read-Host -Prompt "Enter PAT for $dryRunOrgUrl" -AsSecureString
    $Pat = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePat)
    )
}

$base64Auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$Pat"))
$headers = @{
    Authorization  = "Basic $base64Auth"
    "Content-Type" = "application/json"
}

$passed = 0
$failed = 0
$warnings = 0
$reportLines = @(
    "Dry-Run Validation Report",
    "Organization: $dryRunOrgUrl",
    "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "=" * 60,
    ""
)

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

# ── 1. Connectivity ─────────────────────────────────────────────────────────
Write-Host "1. Connectivity" -ForegroundColor Yellow

try {
    $null = Invoke-RestMethod -Uri "$dryRunOrgUrl/_apis/projects?`$top=1&api-version=7.1" -Headers $headers -TimeoutSec 30
    Write-Check "API connectivity" "PASS" "Connected to $dryRunOrgUrl"
} catch {
    Write-Check "API connectivity" "FAIL" "Cannot connect: $($_.Exception.Message)"
    Write-Host ""
    Write-Host "  Cannot proceed without connectivity. Check PAT and org URL." -ForegroundColor Red
    exit 1
}

# ── 2. Projects ─────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "2. Projects" -ForegroundColor Yellow

$cloudProjects = Invoke-RestMethod -Uri "$dryRunOrgUrl/_apis/projects?`$top=1000&api-version=7.1" -Headers $headers
$cloudProjectCount = $cloudProjects.count
Write-Check "Cloud project count" "INFO" "$cloudProjectCount projects"

# Compare with on-prem
$onPremProjectCount = $null
try {
    $collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
    $onPremProjects = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?`$top=1000&api-version=5.0" -UseDefaultCredentials -TimeoutSec 10
    $onPremProjectCount = $onPremProjects.count

    if ($cloudProjectCount -eq $onPremProjectCount) {
        Write-Check "Project count match" "PASS" "Cloud: $cloudProjectCount = On-prem: $onPremProjectCount"
    } elseif ($cloudProjectCount -gt 0 -and [math]::Abs($cloudProjectCount - $onPremProjectCount) -le 1) {
        Write-Check "Project count match" "WARN" "Cloud: $cloudProjectCount, On-prem: $onPremProjectCount (close but not exact)"
    } else {
        Write-Check "Project count match" "FAIL" "Cloud: $cloudProjectCount, On-prem: $onPremProjectCount"
    }
} catch {
    Write-Check "On-prem comparison" "WARN" "Could not query on-prem (may be detached)"
}

# Export project list
$projectsCsvPath = Join-Path $dryRunDir "cloud-projects.csv"
$cloudProjects.value | Select-Object name, state, visibility, lastUpdateTime |
    Export-Csv -Path $projectsCsvPath -NoTypeInformation -Encoding UTF8
$reportLines += "  Projects exported to: $projectsCsvPath"

# ── 3. Repositories ─────────────────────────────────────────────────────────
Write-Host ""
Write-Host "3. Repositories" -ForegroundColor Yellow

$totalRepos = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $repos = Invoke-RestMethod -Uri "$dryRunOrgUrl/$($proj.name)/_apis/git/repositories?api-version=7.1" -Headers $headers
        $repoCount = $repos.count
        $totalRepos += $repoCount
        if ($repoCount -gt 0) {
            Write-Check "$($proj.name) repos" "PASS" "$repoCount Git repositories"
        } else {
            Write-Check "$($proj.name) repos" "INFO" "0 Git repositories (may use TFVC)"
        }
    } catch {
        Write-Check "$($proj.name) repos" "WARN" "Could not query: $($_.Exception.Message)"
    }
}
$reportLines += "  Total repositories across all projects: $totalRepos"

# ── 4. Work Items (sample per project) ──────────────────────────────────────
Write-Host ""
Write-Host "4. Work Items (sample query per project)" -ForegroundColor Yellow

$totalWorkItems = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $wiqlBody = @{
            query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($proj.name)'"
        } | ConvertTo-Json

        $wiResult = Invoke-RestMethod -Uri "$dryRunOrgUrl/$($proj.name)/_apis/wit/wiql?api-version=7.1" -Headers $headers -Method Post -Body $wiqlBody
        $wiCount = if ($wiResult.workItems) { $wiResult.workItems.Count } else { 0 }
        $totalWorkItems += $wiCount

        if ($wiCount -gt 0) {
            Write-Check "$($proj.name) work items" "PASS" "$wiCount work items found"
        } else {
            Write-Check "$($proj.name) work items" "INFO" "0 work items"
        }
    } catch {
        Write-Check "$($proj.name) work items" "WARN" "Could not query: $($_.Exception.Message)"
    }
}
$reportLines += "  Total work items across all projects: $totalWorkItems"

# ── 5. Build Definitions ────────────────────────────────────────────────────
Write-Host ""
Write-Host "5. Build Definitions" -ForegroundColor Yellow

$totalBuilds = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $builds = Invoke-RestMethod -Uri "$dryRunOrgUrl/$($proj.name)/_apis/build/definitions?api-version=7.1" -Headers $headers
        $buildCount = $builds.count
        $totalBuilds += $buildCount

        if ($buildCount -gt 0) {
            Write-Check "$($proj.name) builds" "PASS" "$buildCount build definitions"
        } else {
            Write-Check "$($proj.name) builds" "INFO" "0 build definitions"
        }
    } catch {
        Write-Check "$($proj.name) builds" "WARN" "Could not query: $($_.Exception.Message)"
    }
}
$reportLines += "  Total build definitions across all projects: $totalBuilds"

# ── 6. Users and Access Levels ──────────────────────────────────────────────
Write-Host ""
Write-Host "6. Users and Access Levels" -ForegroundColor Yellow

$allCloudUsers = @()
$continuationToken = ""

do {
    $entUrl = "https://vsaex.dev.azure.com/$dryRunOrgName/_apis/userentitlements?top=500&api-version=7.1-preview.3"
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

$cloudUserCount = $allCloudUsers.Count
Write-Check "Cloud users" "INFO" "$cloudUserCount users in org"

# Access level distribution
$accessGroups = $allCloudUsers | Group-Object { $_.accessLevel.accountLicenseType } | Sort-Object Count -Descending
$reportLines += "  User access level distribution:"
foreach ($group in $accessGroups) {
    Write-Check "  $($group.Name)" "INFO" "$($group.Count) users"
    $reportLines += "    $($group.Name): $($group.Count)"
}

# Export users
$cloudUsersCsvPath = Join-Path $dryRunDir "cloud-users.csv"
$allCloudUsers | ForEach-Object {
    [PSCustomObject]@{
        DisplayName   = $_.user.displayName
        PrincipalName = $_.user.principalName
        MailAddress   = $_.user.mailAddress
        AccessLevel   = $_.accessLevel.accountLicenseType
        Status        = $_.accessLevel.status
        UserType      = $_.user.subjectKind
    }
} | Export-Csv -Path $cloudUsersCsvPath -NoTypeInformation -Encoding UTF8
$reportLines += "  Users exported to: $cloudUsersCsvPath"

# Compare with identity map
$exportDir = $config.export.outputPath
$identityMap = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($identityMap) {
    $identities = Import-Csv $identityMap.FullName -Encoding UTF8
    $expectedActive = ($identities | Where-Object { $_.'Expected Import Status' -eq 'Active' }).Count

    if ($cloudUserCount -ge $expectedActive) {
        Write-Check "User count vs identity map" "PASS" "Cloud: $cloudUserCount >= Expected active: $expectedActive"
    } else {
        Write-Check "User count vs identity map" "WARN" "Cloud: $cloudUserCount < Expected active: $expectedActive (some may not have signed in yet)"
    }
}

# ── 7. Overall Assessment ───────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Validation Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Passed:   $passed" -ForegroundColor Green
Write-Host "  Failed:   $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
Write-Host "  Warnings: $warnings" -ForegroundColor $(if ($warnings -gt 0) { "Yellow" } else { "Green" })
Write-Host ""
Write-Host "  Projects:     $cloudProjectCount" -ForegroundColor Gray
Write-Host "  Repositories: $totalRepos" -ForegroundColor Gray
Write-Host "  Work Items:   $totalWorkItems" -ForegroundColor Gray
Write-Host "  Build Defs:   $totalBuilds" -ForegroundColor Gray
Write-Host "  Users:        $cloudUserCount" -ForegroundColor Gray

# ── Save Report ─────────────────────────────────────────────────────────────
$reportLines += ""
$reportLines += "=" * 60
$reportLines += "Summary: $passed passed, $failed failed, $warnings warnings"
$reportLines += ""
$reportLines += "Data totals:"
$reportLines += "  Projects:          $cloudProjectCount"
if ($onPremProjectCount) { $reportLines += "  Projects (on-prem): $onPremProjectCount" }
$reportLines += "  Repositories:      $totalRepos"
$reportLines += "  Work Items:        $totalWorkItems"
$reportLines += "  Build Definitions: $totalBuilds"
$reportLines += "  Users:             $cloudUserCount"

$reportPath = Join-Path $dryRunDir "validation-report.txt"
$reportLines | Out-File -FilePath $reportPath -Encoding UTF8
Write-Host ""
Write-Host "  Report: $reportPath" -ForegroundColor Gray

# Save overall summary
$overallResult = if ($failed -eq 0) { "PASS" } else { "FAIL" }
$summaryLines = @(
    "Dry-Run Summary",
    "=" * 60,
    "Timestamp:      $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "Organization:   $dryRunOrgUrl",
    "Import result:  $($state.importResult)",
    "Import time:    $($state.importTime)",
    "Validation:     $overallResult ($passed passed, $failed failed, $warnings warnings)",
    "",
    "Data totals:",
    "  Projects:     $cloudProjectCount",
    "  Repos:        $totalRepos",
    "  Work Items:   $totalWorkItems",
    "  Build Defs:   $totalBuilds",
    "  Users:        $cloudUserCount",
    "",
    "Recommendation:"
)

if ($failed -eq 0 -and $warnings -le 2) {
    $summaryLines += "  PROCEED to production migration."
    $summaryLines += "  Run 05-cleanup-dry-run.ps1 first to delete the test org."
} elseif ($failed -eq 0) {
    $summaryLines += "  Review warnings before proceeding."
    $summaryLines += "  Warnings may indicate non-blocking issues."
} else {
    $summaryLines += "  DO NOT proceed to production. Investigate failures first."
}

$summaryPath = Join-Path $dryRunDir "dry-run-summary.txt"
$summaryLines | Out-File -FilePath $summaryPath -Encoding UTF8
Write-Host "  Summary: $summaryPath" -ForegroundColor Gray

# Update state
$state | Add-Member -NotePropertyName "validationResult" -NotePropertyValue $overallResult -Force
$state | Add-Member -NotePropertyName "validationPassed" -NotePropertyValue $passed -Force
$state | Add-Member -NotePropertyName "validationFailed" -NotePropertyValue $failed -Force
$state | Add-Member -NotePropertyName "validationWarnings" -NotePropertyValue $warnings -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

# ── Next Steps ──────────────────────────────────────────────────────────────
Write-Host ""
if ($failed -eq 0) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Dry-Run Validation PASSED" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Review the reports, then:" -ForegroundColor Yellow
    Write-Host "    1. Run 05-cleanup-dry-run.ps1 to delete the test org" -ForegroundColor Gray
    Write-Host "    2. Proceed to production: scripts/07-run-import.ps1 -ImportType ProductionRun" -ForegroundColor Gray
} else {
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  Dry-Run Validation has FAILURES" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Review the report: $reportPath" -ForegroundColor Gray
    Write-Host "  Fix issues and re-run the dry run." -ForegroundColor Gray
}
