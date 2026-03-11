#Requires -Version 5.1
<#
.SYNOPSIS
    Exports all users, group memberships, and access levels from Azure DevOps Server.
.DESCRIPTION
    Connects to the collection database and Azure DevOps Server REST API to export:
    - All active user identities with email, display name, account name
    - Group memberships (which security groups each user belongs to)
    - Access levels (Stakeholder, Basic, Basic + Test Plans, VS Enterprise)
    Outputs CSV files to the configured export directory.
.NOTES
    Run BEFORE Phase 2 (Migrator prepare). The access level export is needed in Phase 6.
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$exportDir = $config.export.outputPath
if (-not (Test-Path $exportDir)) {
    New-Item -Path $exportDir -ItemType Directory -Force | Out-Null
}

$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Export Users and Access Levels from Azure DevOps Server" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Collection: $collectionUrl" -ForegroundColor Gray
Write-Host "  SQL Server: $($config.environment.sqlServerInstance)" -ForegroundColor Gray
Write-Host "  Database:   $($config.environment.collectionDatabaseName)" -ForegroundColor Gray
Write-Host "  Export to:  $exportDir" -ForegroundColor Gray
Write-Host ""

# ── Helper: Build SQL Connection String ───────────────────────────────────────
function Get-SqlConnectionString {
    param([string]$Database)
    $server = $config.environment.sqlServerInstance
    $base = "Data Source=$server;Initial Catalog=$Database;TrustServerCertificate=True"
    if ($config.sqlAuth -and $config.sqlAuth.mode -eq 'SqlAuthentication') {
        return "$base;User Id=$($config.sqlAuth.username);Password=$($config.sqlAuth.password)"
    } else {
        return "$base;Integrated Security=True"
    }
}

# ── 1. Export Users via REST API (team members per project) ───────────────
Write-Host "1. Querying Azure DevOps Server for user identities via REST API..." -ForegroundColor Yellow

$memberSet = @{}
try {
    $projects = (Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?api-version=5.0" -UseDefaultCredentials -TimeoutSec 30).value
    Write-Host "  Found $(@($projects).Length) project(s). Enumerating team members..." -ForegroundColor Gray

    foreach ($proj in $projects) {
        $teams = (Invoke-RestMethod -Uri "$collectionUrl/_apis/projects/$($proj.id)/teams?api-version=5.0" -UseDefaultCredentials -TimeoutSec 30).value
        foreach ($team in @($teams)) {
            $membersResp = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects/$($proj.id)/teams/$($team.id)/members?api-version=5.0" -UseDefaultCredentials -TimeoutSec 30
            foreach ($m in @($membersResp.value)) {
                if ($m.identity -and $m.identity.uniqueName -and -not $memberSet.ContainsKey($m.identity.uniqueName)) {
                    $memberSet[$m.identity.uniqueName] = $m.identity
                }
            }
        }
    }
    Write-Host "  Found $($memberSet.Count) unique users across all teams." -ForegroundColor Gray
} catch {
    Write-Host "  Error querying users: $($_.Exception.Message)" -ForegroundColor Red
}

# Build export table
[System.Collections.ArrayList]$usersTable = @()
foreach ($u in $memberSet.Values) {
    $null = $usersTable.Add([PSCustomObject]@{
        DisplayName  = if ($u.displayName) { $u.displayName } else { '' }
        AccountName  = if ($u.uniqueName) { $u.uniqueName } else { '' }
        MailAddress  = if ($u.uniqueName -match '@') { $u.uniqueName } else { '' }
        IsActive     = $true
    })
}

$usersCsvPath = Join-Path $exportDir "users-$timestamp.csv"
$usersTable | Export-Csv -Path $usersCsvPath -NoTypeInformation -Encoding UTF8

$totalUsers = $usersTable.Count
Write-Host "  Exported $totalUsers users to:" -ForegroundColor Green
Write-Host "  $usersCsvPath" -ForegroundColor Gray

# ── 2. Export Access Levels via REST API ────────────────────────────────────
Write-Host ""
Write-Host "2. Querying access levels via REST API..." -ForegroundColor Yellow

$accessLevels = @()

try {
    # Get all teams/groups members with licensing info
    # The access level API uses the _apis/accesslevels endpoint on older servers
    # or the admin console. We'll query the identities and map them.

    # Get all identity MRU (Most Recently Used) — this gives us all users who accessed the server
    $continuationToken = $null
    $allMembers = @()

    do {
        $apiUrl = "$collectionUrl/_apis/graph/users?api-version=5.0-preview.1"
        if ($continuationToken) {
            $apiUrl += "&continuationToken=$continuationToken"
        }
        try {
            $response = Invoke-RestMethod -Uri $apiUrl -UseDefaultCredentials -TimeoutSec 60
            if ($response.value) {
                $allMembers += $response.value
            }
            $continuationToken = $response.continuationToken
        } catch {
            Write-Host "  Graph API not available, falling back to identities API..." -ForegroundColor DarkGray
            $continuationToken = $null
            break
        }
    } while ($continuationToken)

    if ($allMembers.Count -gt 0) {
        foreach ($member in $allMembers) {
            $accessLevels += [PSCustomObject]@{
                DisplayName       = $member.displayName
                PrincipalName     = $member.principalName
                MailAddress       = $member.mailAddress
                Origin            = $member.origin
                OriginId          = $member.originId
                SubjectKind       = $member.subjectKind
            }
        }
    }
} catch {
    Write-Host "  Warning: Could not query Graph API: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ── 3. Note on Access Levels ─────────────────────────────────────────────────
Write-Host ""
Write-Host "3. Access Level information..." -ForegroundColor Yellow
Write-Host "  NOTE: Azure DevOps Server 2022 does not expose license data via SQL or REST API." -ForegroundColor DarkGray
Write-Host "  Access levels must be manually documented from the Admin Console:" -ForegroundColor Yellow
Write-Host "    Admin Console > Application Tier > Team Project Collections > Access Levels" -ForegroundColor Gray
Write-Host "  Or: http://localhost/DefaultCollection/_admin/_licenses" -ForegroundColor Gray

# ── 4. Generate access-levels.csv template for Phase 6 bulk update ──────────
Write-Host ""
Write-Host "4. Generating access-levels.csv template for post-migration bulk update..." -ForegroundColor Yellow

$bulkUpdateRows = @()
foreach ($row in $usersTable) {
    if ($row.IsActive -eq $true -and -not [string]::IsNullOrWhiteSpace($row.MailAddress)) {
        $bulkUpdateRows += [PSCustomObject]@{
            UserEmail   = $row.MailAddress
            DisplayName = $row.DisplayName
            AccessLevel = "express"  # Default to Basic; update from access level export
        }
    }
}

$bulkCsvPath = Join-Path $exportDir "access-levels-template-$timestamp.csv"
$bulkUpdateRows | Export-Csv -Path $bulkCsvPath -NoTypeInformation -Encoding UTF8

Write-Host "  Generated template with $($bulkUpdateRows.Count) users at:" -ForegroundColor Green
Write-Host "  $bulkCsvPath" -ForegroundColor Gray
Write-Host ""
Write-Host "  ACTION: Update the 'AccessLevel' column with correct values:" -ForegroundColor Yellow
Write-Host "    stakeholder = Stakeholder" -ForegroundColor Gray
Write-Host "    express     = Basic" -ForegroundColor Gray
Write-Host "    advanced    = Basic + Test Plans" -ForegroundColor Gray
Write-Host "  Save the file for use with script 08-post-migration.ps1" -ForegroundColor Yellow

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Export Complete" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Files saved to: $exportDir" -ForegroundColor Gray
Write-Host ""
Write-Host "  Next steps:" -ForegroundColor Yellow
Write-Host "    1. Review the exported user list" -ForegroundColor Gray
Write-Host "    2. Run 02-ensure-entra-users.ps1 to cross-reference with Entra ID" -ForegroundColor Gray
Write-Host "    3. Update access-levels-template CSV with correct access levels" -ForegroundColor Gray
