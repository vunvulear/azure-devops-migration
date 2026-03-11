#Requires -Version 5.1
<#
.SYNOPSIS
    Interactive guided checklist for all manual post-migration tasks.
.DESCRIPTION
    Walks through every manual task required after production migration:
    - Organization rename
    - Billing setup
    - Build agent configuration
    - Service connection recreation
    - Secret re-entry
    - Extension reinstallation
    - GitHub connection fixes
    - Git remote / TFVC workspace updates
    - External integration updates
    - Team notification
    - On-prem decommission planning
    Each task is prompted, tracked, and saved to a checklist file.
.NOTES
    Corresponds to execution/phase-6-post-migration.md
    Run AFTER 05-restore-access-levels.ps1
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
Write-Host "  Post-Migration Tasks Checklist" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Organization: $orgUrl" -ForegroundColor Gray
Write-Host ""
Write-Host "  Work through each task below." -ForegroundColor Yellow
Write-Host "  Answer 'done', 'skip', or 'na' (not applicable) for each." -ForegroundColor Yellow
Write-Host "  Progress is saved — you can re-run to continue where you left off." -ForegroundColor Yellow
Write-Host ""

# ── Load or Initialize Checklist ────────────────────────────────────────────
$checklistPath = Join-Path $prodDir "post-migration-checklist.json"
if (Test-Path $checklistPath) {
    $checklist = Get-Content $checklistPath -Raw | ConvertFrom-Json
    Write-Host "  Resuming from saved checklist." -ForegroundColor DarkGray
    Write-Host ""
} else {
    $checklist = [PSCustomObject]@{}
}

function Invoke-Task {
    param(
        [string]$Id,
        [string]$Title,
        [string]$Description,
        [string[]]$Steps,
        [string]$Url,
        [string]$Deadline
    )

    # Check if already completed
    if ($checklist.PSObject.Properties[$Id]) {
        $existing = $checklist.$Id
        if ($existing -eq "done" -or $existing -eq "skip" -or $existing -eq "na") {
            Write-Host "  [$($existing.ToUpper().PadRight(4))] $Title" -ForegroundColor DarkGray
            return
        }
    }

    Write-Host ""
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host "  $Title" -ForegroundColor Yellow
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  $Description" -ForegroundColor Gray
    Write-Host ""

    if ($Steps) {
        Write-Host "  Steps:" -ForegroundColor White
        $stepNum = 1
        foreach ($step in $Steps) {
            Write-Host "    $stepNum. $step" -ForegroundColor Gray
            $stepNum++
        }
        Write-Host ""
    }

    if ($Url) {
        Write-Host "  URL: $Url" -ForegroundColor Cyan
        Write-Host ""
    }

    if ($Deadline) {
        Write-Host "  DEADLINE: $Deadline" -ForegroundColor Red
        Write-Host ""
    }

    $response = Read-Host "  Status? (done/skip/na/pause)"

    if ($response -eq "pause") {
        Write-Host "  Paused. Re-run this script to continue." -ForegroundColor Yellow
        # Save current state
        $checklist | ConvertTo-Json -Depth 5 | Set-Content $checklistPath -Encoding UTF8
        exit 0
    }

    if ($response -notin @("done", "skip", "na")) {
        $response = "pending"
    }

    $checklist | Add-Member -NotePropertyName $Id -NotePropertyValue $response -Force
    $checklist | ConvertTo-Json -Depth 5 | Set-Content $checklistPath -Encoding UTF8

    $color = switch ($response) {
        "done" { "Green" }
        "skip" { "Yellow" }
        "na"   { "DarkGray" }
        default { "Red" }
    }
    Write-Host "  [$($response.ToUpper())]" -ForegroundColor $color
}

# ══════════════════════════════════════════════════════════════════════════════
# TASKS
# ══════════════════════════════════════════════════════════════════════════════

Invoke-Task -Id "rename_org" `
    -Title "1. Rename Organization" `
    -Description "If you used a temporary import name, rename the org to your desired final name." `
    -Steps @(
        "Go to Organization Settings > Overview",
        "Click 'Rename' under Organization Name",
        "Enter the desired name: $($config.azure.desiredOrgName)",
        "Note: Old URL redirects for a short time only"
    ) `
    -Url "$orgUrl/_settings/"

Invoke-Task -Id "setup_billing" `
    -Title "2. Set Up Billing" `
    -Description "Connect an Azure subscription for billing. Without this, paid features stop at month end." `
    -Steps @(
        "Go to Organization Settings > Billing",
        "Click 'Set up billing'",
        "Select Azure subscription: $($config.azure.subscriptionId)",
        "Set paid user counts for Basic and Basic + Test Plans",
        "Verify the billing page shows the subscription"
    ) `
    -Url "$orgUrl/_settings/billing" `
    -Deadline "Before end of current month"

Invoke-Task -Id "verify_access_levels" `
    -Title "3. Verify Access Levels" `
    -Description "Confirm access levels were restored correctly by 05-restore-access-levels.ps1." `
    -Steps @(
        "Go to Organization Settings > Users",
        "Spot-check a few users against the on-prem export",
        "Verify VS Enterprise subscribers are assigned correctly",
        "Check the access-level-changes.csv in $prodDir"
    ) `
    -Url "$orgUrl/_settings/users"

Invoke-Task -Id "configure_agents" `
    -Title "4. Configure Build Agents" `
    -Description "Self-hosted agents do NOT migrate. Reconfigure them to point to the cloud org." `
    -Steps @(
        "Go to Organization Settings > Agent Pools",
        "Recreate any custom agent pools",
        "On each agent machine: reconfigure the agent with the new org URL",
        "  .\config.cmd --url $orgUrl --auth pat --token <PAT>",
        "Verify agents appear as Online in the portal",
        "Run a test build to confirm agents work"
    ) `
    -Url "$orgUrl/_settings/agentpools"

Invoke-Task -Id "service_connections" `
    -Title "5. Recreate Service Connections" `
    -Description "Service connections migrate as placeholders. Re-enter credentials for each." `
    -Steps @(
        "For each project: go to Project Settings > Service Connections",
        "Edit each connection and re-enter credentials/secrets",
        "Common types: Azure Resource Manager, Docker, NuGet, GitHub",
        "Test each connection using the 'Verify' button",
        "Refer to your documented service connections list"
    ) `
    -Url "$orgUrl/_settings/"

Invoke-Task -Id "reenter_secrets" `
    -Title "6. Re-Enter Variable Group Secrets" `
    -Description "Secret variables in pipeline libraries are NOT migrated. Re-enter each one." `
    -Steps @(
        "For each project: go to Pipelines > Library",
        "Open each variable group",
        "Re-enter values for all secret (locked) variables",
        "Refer to your secret variables inventory",
        "Run a test pipeline to verify secrets work"
    )

Invoke-Task -Id "install_extensions" `
    -Title "7. Reinstall Marketplace Extensions" `
    -Description "Extensions are not migrated. Reinstall from the marketplace." `
    -Steps @(
        "Go to Organization Settings > Extensions",
        "Compare with your on-prem extensions list",
        "For each missing extension: search in Marketplace and install",
        "Verify extension-dependent features work (e.g., custom work item types)"
    ) `
    -Url "$orgUrl/_settings/extensions"

Invoke-Task -Id "github_connections" `
    -Title "8. Fix GitHub Connections" `
    -Description "GitHub webhooks point to the old on-prem URL. Update them if you use GitHub integration." `
    -Steps @(
        "For each GitHub repo connected to Azure DevOps:",
        "Go to GitHub repo > Settings > Webhooks",
        "Update the webhook URL from the on-prem server to $orgUrl",
        "Or remove and recreate the GitHub service connection",
        "Test by pushing a commit and verifying the pipeline triggers"
    )

Invoke-Task -Id "update_git_remotes" `
    -Title "9. Update Git Remotes (ALL DEVELOPERS)" `
    -Description "Every developer must update their Git remote URLs to point to the cloud org." `
    -Steps @(
        "Send instructions to all developers:",
        "  git remote set-url origin https://dev.azure.com/$orgName/<project>/_git/<repo>",
        "Or for SSH: git@ssh.dev.azure.com:v3/$orgName/<project>/<repo>",
        "Developers should git fetch to verify connectivity",
        "Consider a script or wiki page with project-specific URLs"
    )

Invoke-Task -Id "update_tfvc_workspaces" `
    -Title "10. Update TFVC Workspaces" `
    -Description "If you use TFVC, developers must update their workspace server mappings." `
    -Steps @(
        "In Visual Studio: File > Source Control > Advanced > Workspaces",
        "Edit the workspace and change server URL to $orgUrl",
        "Remap all paths from the old server to the new org",
        "Get Latest to verify connectivity"
    )

Invoke-Task -Id "update_integrations" `
    -Title "11. Update External Integrations" `
    -Description "Any webhooks, APIs, or tools pointing to the on-prem server must be updated." `
    -Steps @(
        "Review your external integration inventory",
        "Update webhook URLs in external systems",
        "Update any CI/CD tools that reference the on-prem URL",
        "Update monitoring/alerting endpoints",
        "Test each integration"
    )

Invoke-Task -Id "configure_azure_artifacts" `
    -Title "12. Configure Azure Artifacts" `
    -Description "If you used package management, configure feeds and upstream sources." `
    -Steps @(
        "Go to Artifacts in each project",
        "Verify feeds migrated correctly",
        "Update nuget.config / pip.conf / .npmrc files to new feed URLs",
        "Test package restore and publish"
    ) `
    -Url "$orgUrl/_artifacts"

Invoke-Task -Id "notify_teams" `
    -Title "13. Notify Teams" `
    -Description "Send the migration complete notification to all stakeholders." `
    -Steps @(
        "Send email/Teams message announcing:",
        "  - Migration is complete",
        "  - New URL: $orgUrl",
        "  - Action required: update Git remotes",
        "  - Report issues to: <your contact>",
        "  - Old server will be decommissioned on: <date>"
    )

Invoke-Task -Id "plan_decommission" `
    -Title "14. Plan On-Premises Decommission" `
    -Description "After a validation period (2-4 weeks), plan the on-prem server shutdown." `
    -Steps @(
        "Keep on-prem server running (read-only) for the validation period",
        "Monitor the cloud org for any missing data reports",
        "After validation period: take a final SQL backup",
        "Document the decommission date",
        "Shut down the Azure DevOps Server services",
        "Archive or delete the SQL databases"
    ) `
    -Deadline "Plan for 2-4 weeks after migration"

# ══════════════════════════════════════════════════════════════════════════════
# SUMMARY
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Post-Migration Checklist Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$taskCount = 0
$doneCount = 0
$skipCount = 0
$naCount = 0
$pendingCount = 0

$summaryLines = @(
    "Post-Migration Checklist",
    "Organization: $orgUrl",
    "Updated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "=" * 60,
    ""
)

foreach ($prop in $checklist.PSObject.Properties) {
    $taskCount++
    $status = $prop.Value
    switch ($status) {
        "done" { $doneCount++; $icon = "[DONE]" }
        "skip" { $skipCount++; $icon = "[SKIP]" }
        "na"   { $naCount++; $icon = "[N/A] " }
        default { $pendingCount++; $icon = "[PEND]" }
    }
    $summaryLines += "$icon $($prop.Name)"
}

$summaryLines += ""
$summaryLines += "Total: $taskCount tasks"
$summaryLines += "  Done:    $doneCount"
$summaryLines += "  Skipped: $skipCount"
$summaryLines += "  N/A:     $naCount"
$summaryLines += "  Pending: $pendingCount"

Write-Host "  Done:    $doneCount" -ForegroundColor Green
Write-Host "  Skipped: $skipCount" -ForegroundColor Yellow
Write-Host "  N/A:     $naCount" -ForegroundColor DarkGray
Write-Host "  Pending: $pendingCount" -ForegroundColor $(if ($pendingCount -gt 0) { "Red" } else { "Green" })

# Save text summary
$summaryTextPath = Join-Path $prodDir "post-migration-checklist.txt"
$summaryLines | Out-File -FilePath $summaryTextPath -Encoding UTF8
Write-Host ""
Write-Host "  Checklist: $summaryTextPath" -ForegroundColor Gray

# ── Final Production Summary ────────────────────────────────────────────────
$prodSummaryPath = Join-Path $prodDir "production-summary.txt"
$prodSummary = @(
    "PRODUCTION MIGRATION SUMMARY",
    "=" * 60,
    "Date:           $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "Organization:   $orgUrl",
    "Import result:  $($state.importResult)",
    "Import time:    $($state.importTime)",
    "Validation:     $($state.validationResult)",
    ""
    "Data:"
    "  Projects:     $($state.cloudProjectCount)"
    "  Repos:        $($state.totalRepos)"
    "  Work Items:   $($state.totalWorkItems)"
    "  Users:        $($state.cloudUserCount)"
    ""
    "Post-Migration Tasks: $doneCount done, $skipCount skipped, $naCount n/a, $pendingCount pending"
    ""
    "=" * 60
)

if ($pendingCount -eq 0) {
    $prodSummary += "MIGRATION COMPLETE. All tasks addressed."
} else {
    $prodSummary += "$pendingCount tasks remaining. Re-run 06-post-migration-tasks.ps1 to continue."
}

$prodSummary | Out-File -FilePath $prodSummaryPath -Encoding UTF8
Write-Host "  Summary:   $prodSummaryPath" -ForegroundColor Gray

# ── Final Message ───────────────────────────────────────────────────────────
Write-Host ""
if ($pendingCount -eq 0) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  MIGRATION COMPLETE" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  All post-migration tasks have been addressed." -ForegroundColor Green
    Write-Host "  Organization: $orgUrl" -ForegroundColor White
    Write-Host ""
    Write-Host "  Remember:" -ForegroundColor Yellow
    Write-Host "    - Keep on-prem server for 2-4 weeks as safety net" -ForegroundColor Gray
    Write-Host "    - Monitor the cloud org for reported issues" -ForegroundColor Gray
    Write-Host "    - Take a final SQL backup before decommissioning" -ForegroundColor Gray
} else {
    Write-Host "  $pendingCount tasks still pending." -ForegroundColor Yellow
    Write-Host "  Re-run this script to continue where you left off." -ForegroundColor Gray
}
