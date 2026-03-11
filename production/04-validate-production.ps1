#Requires -Version 5.1
<#
.SYNOPSIS
    Performs deep validation of the production-migrated organization.
.DESCRIPTION
    Connects to the migrated Azure DevOps Services org and validates:
    - Project count (compared to on-prem and dry-run)
    - Git repositories per project
    - Work item sample queries per project
    - Build/release definitions per project
    - User count and access level distribution
    - Generates a detailed validation report
.NOTES
    Requires a PAT for the new production org.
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

# ── Load Production State ───────────────────────────────────────────────────
$stateFile = Join-Path $PSScriptRoot ".production-state.json"
if (-not (Test-Path $stateFile)) {
    Write-Error "Production state file not found. Run previous scripts first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$prodDir = $state.prodDir
$orgName = $state.orgName
$orgUrl = $state.orgUrl

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Validate Production Organization" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Organization: $orgUrl" -ForegroundColor Gray
Write-Host "  Report dir:   $prodDir" -ForegroundColor Gray
Write-Host ""

# ── Get PAT ─────────────────────────────────────────────────────────────────
if ([string]::IsNullOrWhiteSpace($Pat)) {
    Write-Host "  A Personal Access Token (PAT) is needed for the new org." -ForegroundColor Yellow
    Write-Host "  Create one at: $orgUrl/_usersSettings/tokens" -ForegroundColor Gray
    Write-Host "  Scopes: Full access" -ForegroundColor Gray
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

$passed = 0
$failed = 0
$warnings = 0
$reportLines = @(
    "Production Validation Report",
    "Organization: $orgUrl",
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
    $null = Invoke-RestMethod -Uri "$orgUrl/_apis/projects?`$top=1&api-version=7.1" -Headers $headers -TimeoutSec 30
    Write-Check "API connectivity" "PASS" "Connected to $orgUrl"
} catch {
    Write-Check "API connectivity" "FAIL" "Cannot connect: $($_.Exception.Message)"
    Write-Host "  Cannot proceed. Check PAT and org URL." -ForegroundColor Red
    exit 1
}

# ── 2. Projects ─────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "2. Projects" -ForegroundColor Yellow

$cloudProjects = Invoke-RestMethod -Uri "$orgUrl/_apis/projects?`$top=1000&api-version=7.1" -Headers $headers
$cloudProjectCount = $cloudProjects.count
Write-Check "Cloud project count" "INFO" "$cloudProjectCount projects"

# Compare with on-prem
$onPremProjectCount = $null
try {
    $collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
    $onPremProjects = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?`$top=1000&api-version=5.0" -UseDefaultCredentials -TimeoutSec 10
    $onPremProjectCount = $onPremProjects.count
    if ($cloudProjectCount -eq $onPremProjectCount) {
        Write-Check "Project count vs on-prem" "PASS" "Cloud: $cloudProjectCount = On-prem: $onPremProjectCount"
    } else {
        Write-Check "Project count vs on-prem" "FAIL" "Cloud: $cloudProjectCount, On-prem: $onPremProjectCount"
    }
} catch {
    Write-Check "On-prem comparison" "WARN" "Could not query on-prem (detached)"
}

# Compare with dry-run
$exportDir = $config.export.outputPath
$dryRunDirs = Get-ChildItem -Path $exportDir -Filter "dry-run-*" -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
if ($dryRunDirs) {
    $dryRunProjectsCsv = Join-Path $dryRunDirs[0].FullName "cloud-projects.csv"
    if (Test-Path $dryRunProjectsCsv) {
        $dryRunProjectCount = (Import-Csv $dryRunProjectsCsv).Count
        if ($cloudProjectCount -eq $dryRunProjectCount) {
            Write-Check "Project count vs dry-run" "PASS" "Production: $cloudProjectCount = Dry-run: $dryRunProjectCount"
        } else {
            Write-Check "Project count vs dry-run" "WARN" "Production: $cloudProjectCount, Dry-run: $dryRunProjectCount"
        }
    }
}

# Export project list
$projectsCsvPath = Join-Path $prodDir "cloud-projects.csv"
$cloudProjects.value | Select-Object name, state, visibility, lastUpdateTime |
    Export-Csv -Path $projectsCsvPath -NoTypeInformation -Encoding UTF8

# ── 3. Repositories (all projects) ──────────────────────────────────────────
Write-Host ""
Write-Host "3. Repositories" -ForegroundColor Yellow

$totalRepos = 0
$repoDetails = @()
foreach ($proj in $cloudProjects.value) {
    try {
        $repos = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/git/repositories?api-version=7.1" -Headers $headers
        $repoCount = $repos.count
        $totalRepos += $repoCount

        foreach ($repo in $repos.value) {
            $repoDetails += [PSCustomObject]@{
                Project    = $proj.name
                Repository = $repo.name
                Size       = $repo.size
                DefaultBranch = $repo.defaultBranch
            }
        }

        if ($repoCount -gt 0) {
            Write-Check "$($proj.name)" "PASS" "$repoCount repos"
        } else {
            Write-Check "$($proj.name)" "INFO" "0 repos (may use TFVC)"
        }
    } catch {
        Write-Check "$($proj.name)" "WARN" "Could not query: $($_.Exception.Message)"
    }
}

$reportLines += "  Total repositories: $totalRepos"

# Export repos
if ($repoDetails.Count -gt 0) {
    $repoDetails | Export-Csv -Path (Join-Path $prodDir "cloud-repos.csv") -NoTypeInformation -Encoding UTF8
}

# ── 4. Work Items (all projects) ────────────────────────────────────────────
Write-Host ""
Write-Host "4. Work Items" -ForegroundColor Yellow

$totalWorkItems = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $wiqlBody = @{
            query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($proj.name)'"
        } | ConvertTo-Json

        $wiResult = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/wit/wiql?api-version=7.1" -Headers $headers -Method Post -Body $wiqlBody
        $wiCount = if ($wiResult.workItems) { $wiResult.workItems.Count } else { 0 }
        $totalWorkItems += $wiCount

        if ($wiCount -gt 0) {
            Write-Check "$($proj.name)" "PASS" "$wiCount work items"
        } else {
            Write-Check "$($proj.name)" "INFO" "0 work items"
        }
    } catch {
        Write-Check "$($proj.name)" "WARN" "Could not query: $($_.Exception.Message)"
    }
}
$reportLines += "  Total work items: $totalWorkItems"

# ── 5. Build Definitions (all projects) ─────────────────────────────────────
Write-Host ""
Write-Host "5. Build Definitions" -ForegroundColor Yellow

$totalBuilds = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $builds = Invoke-RestMethod -Uri "$orgUrl/$($proj.name)/_apis/build/definitions?api-version=7.1" -Headers $headers
        $buildCount = $builds.count
        $totalBuilds += $buildCount

        if ($buildCount -gt 0) {
            Write-Check "$($proj.name)" "PASS" "$buildCount build definitions"
        } else {
            Write-Check "$($proj.name)" "INFO" "0 build definitions"
        }
    } catch {
        Write-Check "$($proj.name)" "WARN" "Could not query: $($_.Exception.Message)"
    }
}
$reportLines += "  Total build definitions: $totalBuilds"

# ── 6. Release Definitions (all projects) ───────────────────────────────────
Write-Host ""
Write-Host "6. Release Definitions" -ForegroundColor Yellow

$totalReleases = 0
foreach ($proj in $cloudProjects.value) {
    try {
        $releases = Invoke-RestMethod -Uri "https://vsrm.dev.azure.com/$orgName/$($proj.name)/_apis/release/definitions?api-version=7.1" -Headers $headers
        $releaseCount = $releases.count
        $totalReleases += $releaseCount

        if ($releaseCount -gt 0) {
            Write-Check "$($proj.name)" "PASS" "$releaseCount release definitions"
        }
    } catch {
        # Release API may not be available for all projects
    }
}
if ($totalReleases -gt 0) {
    $reportLines += "  Total release definitions: $totalReleases"
    Write-Check "Total releases" "INFO" "$totalReleases across all projects"
} else {
    Write-Check "Release definitions" "INFO" "0 found (or release API not accessible)"
}

# ── 7. Users and Access Levels ──────────────────────────────────────────────
Write-Host ""
Write-Host "7. Users and Access Levels" -ForegroundColor Yellow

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
        Write-Host "  Warning: Could not query entitlements: $($_.Exception.Message)" -ForegroundColor Yellow
        $continuationToken = $null
    }
} while ($continuationToken)

$cloudUserCount = $allCloudUsers.Count
Write-Check "Cloud users" "INFO" "$cloudUserCount users in org"

$accessGroups = $allCloudUsers | Group-Object { $_.accessLevel.accountLicenseType } | Sort-Object Count -Descending
$reportLines += "  User access level distribution:"
foreach ($group in $accessGroups) {
    Write-Check "  $($group.Name)" "INFO" "$($group.Count) users"
    $reportLines += "    $($group.Name): $($group.Count)"
}

# Export users
$cloudUsersCsvPath = Join-Path $prodDir "cloud-users.csv"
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

# Compare with identity map
$identityMap = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($identityMap) {
    $identities = Import-Csv $identityMap.FullName -Encoding UTF8
    $expectedActive = ($identities | Where-Object { $_.'Expected Import Status' -eq 'Active' }).Count
    if ($cloudUserCount -ge $expectedActive) {
        Write-Check "User count vs identity map" "PASS" "Cloud: $cloudUserCount >= Expected: $expectedActive"
    } else {
        Write-Check "User count vs identity map" "WARN" "Cloud: $cloudUserCount < Expected: $expectedActive"
    }
}

# ── Save Reports ────────────────────────────────────────────────────────────
$reportLines += ""
$reportLines += "=" * 60
$reportLines += "Summary: $passed passed, $failed failed, $warnings warnings"
$reportLines += ""
$reportLines += "Data totals:"
$reportLines += "  Projects:     $cloudProjectCount"
$reportLines += "  Repositories: $totalRepos"
$reportLines += "  Work Items:   $totalWorkItems"
$reportLines += "  Build Defs:   $totalBuilds"
$reportLines += "  Release Defs: $totalReleases"
$reportLines += "  Users:        $cloudUserCount"

$reportPath = Join-Path $prodDir "validation-report.txt"
$reportLines | Out-File -FilePath $reportPath -Encoding UTF8

# Update state with PAT for subsequent scripts
$state | Add-Member -NotePropertyName "validationResult" -NotePropertyValue (if ($failed -eq 0) { "PASS" } else { "FAIL" }) -Force
$state | Add-Member -NotePropertyName "cloudProjectCount" -NotePropertyValue $cloudProjectCount -Force
$state | Add-Member -NotePropertyName "cloudUserCount" -NotePropertyValue $cloudUserCount -Force
$state | Add-Member -NotePropertyName "totalRepos" -NotePropertyValue $totalRepos -Force
$state | Add-Member -NotePropertyName "totalWorkItems" -NotePropertyValue $totalWorkItems -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Validation: $passed passed, $failed failed, $warnings warnings" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Projects:     $cloudProjectCount" -ForegroundColor Gray
Write-Host "  Repositories: $totalRepos" -ForegroundColor Gray
Write-Host "  Work Items:   $totalWorkItems" -ForegroundColor Gray
Write-Host "  Build Defs:   $totalBuilds" -ForegroundColor Gray
Write-Host "  Release Defs: $totalReleases" -ForegroundColor Gray
Write-Host "  Users:        $cloudUserCount" -ForegroundColor Gray
Write-Host ""
Write-Host "  Report: $reportPath" -ForegroundColor Gray
Write-Host ""

if ($failed -eq 0) {
    Write-Host "  Validation PASSED. Next: Run 05-restore-access-levels.ps1" -ForegroundColor Green
} else {
    Write-Host "  Validation has FAILURES. Review the report before proceeding." -ForegroundColor Red
}
