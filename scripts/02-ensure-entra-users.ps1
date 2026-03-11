#Requires -Version 5.1
#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Users, Microsoft.Graph.Identity.SignIns
<#
.SYNOPSIS
    Cross-references on-prem Azure DevOps users with Entra ID and creates missing users.
.DESCRIPTION
    - Reads the exported user list from script 01
    - Connects to Microsoft Entra ID via Microsoft Graph
    - Checks each on-prem user against Entra ID (by mail or UPN)
    - Reports matched, unmatched, and guest users
    - Optionally creates missing users as cloud-only or guest accounts
.NOTES
    Requires Microsoft.Graph PowerShell modules:
      Install-Module Microsoft.Graph.Authentication -Scope CurrentUser
      Install-Module Microsoft.Graph.Users -Scope CurrentUser
      Install-Module Microsoft.Graph.Identity.SignIns -Scope CurrentUser
    
    Run BEFORE Phase 2 (Migrator prepare).
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json"),

    [Parameter(Mandatory = $false)]
    [string]$UserExportCsv,

    [switch]$CreateMissingUsers,

    [switch]$CreateMissingAsGuests,

    [SecureString]$DefaultPassword
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$exportDir = $config.export.outputPath
$tenantDomain = $config.azure.entraIdTenantDomain
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"

# Find the most recent user export if not specified
if (-not $UserExportCsv) {
    $latestExport = Get-ChildItem -Path $exportDir -Filter "users-from-sql-*.csv" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latestExport) {
        Write-Error "No user export CSV found in $exportDir. Run 01-export-users-and-access-levels.ps1 first."
    }
    $UserExportCsv = $latestExport.FullName
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Cross-Reference On-Prem Users with Entra ID" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Tenant:      $tenantDomain" -ForegroundColor Gray
Write-Host "  User export: $UserExportCsv" -ForegroundColor Gray
Write-Host "  Create mode: $(if ($CreateMissingUsers) { 'Cloud-only users' } elseif ($CreateMissingAsGuests) { 'Guest users' } else { 'Report only (dry run)' })" -ForegroundColor Gray
Write-Host ""

# ── 1. Load On-Prem Users ──────────────────────────────────────────────────
Write-Host "1. Loading on-prem user export..." -ForegroundColor Yellow

$onPremUsers = Import-Csv -Path $UserExportCsv -Encoding UTF8
$activeOnPrem = $onPremUsers | Where-Object { $_.IsActive -eq "True" -or $_.IsActive -eq "1" }

Write-Host "  Total users in export: $($onPremUsers.Count)" -ForegroundColor Gray
Write-Host "  Active users: $($activeOnPrem.Count)" -ForegroundColor Gray

# ── 2. Connect to Microsoft Graph ──────────────────────────────────────────
Write-Host ""
Write-Host "2. Connecting to Microsoft Graph..." -ForegroundColor Yellow
Write-Host "  A browser window will open for sign-in." -ForegroundColor Gray
Write-Host "  Sign in with an account that has User.Read.All permission." -ForegroundColor Gray

$scopes = @("User.Read.All")
if ($CreateMissingUsers -or $CreateMissingAsGuests) {
    $scopes += "User.ReadWrite.All"
}

Connect-MgGraph -Scopes $scopes -TenantId $tenantDomain -NoWelcome
Write-Host "  Connected to Microsoft Graph." -ForegroundColor Green

# ── 3. Get All Entra ID Users ──────────────────────────────────────────────
Write-Host ""
Write-Host "3. Loading all Entra ID users (this may take a moment)..." -ForegroundColor Yellow

$entraUsers = Get-MgUser -All -Property DisplayName, UserPrincipalName, Mail, AccountEnabled, UserType -ConsistencyLevel eventual -CountVariable entraCount
Write-Host "  Loaded $($entraUsers.Count) users from Entra ID." -ForegroundColor Green

# Build lookup tables for fast matching
$entraByMail = @{}
$entraByUpn = @{}
$entraByDisplayName = @{}

foreach ($eu in $entraUsers) {
    if ($eu.Mail) {
        $entraByMail[$eu.Mail.ToLower()] = $eu
    }
    if ($eu.UserPrincipalName) {
        $entraByUpn[$eu.UserPrincipalName.ToLower()] = $eu
    }
    if ($eu.DisplayName) {
        if (-not $entraByDisplayName.ContainsKey($eu.DisplayName.ToLower())) {
            $entraByDisplayName[$eu.DisplayName.ToLower()] = $eu
        }
    }
}

# ── 4. Cross-Reference ─────────────────────────────────────────────────────
Write-Host ""
Write-Host "4. Cross-referencing on-prem users against Entra ID..." -ForegroundColor Yellow

$matched = @()
$unmatched = @()
$ambiguous = @()

foreach ($user in $activeOnPrem) {
    $mail = if ($user.MailAddress) { $user.MailAddress.Trim().ToLower() } else { "" }
    $displayName = if ($user.DisplayName) { $user.DisplayName.Trim().ToLower() } else { "" }
    $accountName = if ($user.AccountName) { $user.AccountName.Trim() } else { "" }

    # Extract potential UPN from account name (DOMAIN\user -> user@domain.com)
    $potentialUpn = ""
    if ($accountName -match "\\(.+)$") {
        $samName = $Matches[1]
        $potentialUpn = "$samName@$tenantDomain".ToLower()
    }

    $entraMatch = $null
    $matchMethod = ""

    # Try matching by email first (most reliable)
    if ($mail -and $entraByMail.ContainsKey($mail)) {
        $entraMatch = $entraByMail[$mail]
        $matchMethod = "Email"
    }
    # Then by UPN derived from account name
    elseif ($potentialUpn -and $entraByUpn.ContainsKey($potentialUpn)) {
        $entraMatch = $entraByUpn[$potentialUpn]
        $matchMethod = "UPN"
    }
    # Then by mail matching UPN
    elseif ($mail -and $entraByUpn.ContainsKey($mail)) {
        $entraMatch = $entraByUpn[$mail]
        $matchMethod = "Mail=UPN"
    }
    # Last resort: display name (warn as ambiguous)
    elseif ($displayName -and $entraByDisplayName.ContainsKey($displayName)) {
        $entraMatch = $entraByDisplayName[$displayName]
        $matchMethod = "DisplayName (verify!)"
        $ambiguous += [PSCustomObject]@{
            OnPrem_DisplayName = $user.DisplayName
            OnPrem_AccountName = $user.AccountName
            OnPrem_Mail        = $user.MailAddress
            Entra_UPN          = $entraMatch.UserPrincipalName
            Entra_Mail         = $entraMatch.Mail
            MatchMethod        = $matchMethod
        }
    }

    if ($entraMatch) {
        $matched += [PSCustomObject]@{
            OnPrem_DisplayName = $user.DisplayName
            OnPrem_AccountName = $user.AccountName
            OnPrem_Mail        = $user.MailAddress
            Entra_UPN          = $entraMatch.UserPrincipalName
            Entra_Mail         = $entraMatch.Mail
            Entra_DisplayName  = $entraMatch.DisplayName
            Entra_Enabled      = $entraMatch.AccountEnabled
            Entra_UserType     = $entraMatch.UserType
            MatchMethod        = $matchMethod
        }
    } else {
        $unmatched += [PSCustomObject]@{
            OnPrem_DisplayName = $user.DisplayName
            OnPrem_AccountName = $user.AccountName
            OnPrem_Mail        = $user.MailAddress
            GroupMemberships   = $user.GroupMemberships
        }
    }
}

# ── 5. Report Results ──────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Cross-Reference Results" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Matched:   $($matched.Count)" -ForegroundColor Green
Write-Host "  Unmatched: $($unmatched.Count)" -ForegroundColor $(if ($unmatched.Count -gt 0) { "Red" } else { "Green" })
Write-Host "  Ambiguous: $($ambiguous.Count)" -ForegroundColor $(if ($ambiguous.Count -gt 0) { "Yellow" } else { "Green" })

# Export results
$matchedCsvPath = Join-Path $exportDir "entra-matched-$timestamp.csv"
$unmatchedCsvPath = Join-Path $exportDir "entra-unmatched-$timestamp.csv"

$matched | Export-Csv -Path $matchedCsvPath -NoTypeInformation -Encoding UTF8
Write-Host ""
Write-Host "  Matched users exported to: $matchedCsvPath" -ForegroundColor Gray

if ($unmatched.Count -gt 0) {
    $unmatched | Export-Csv -Path $unmatchedCsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "  Unmatched users exported to: $unmatchedCsvPath" -ForegroundColor Gray
}

if ($ambiguous.Count -gt 0) {
    $ambiguousCsvPath = Join-Path $exportDir "entra-ambiguous-$timestamp.csv"
    $ambiguous | Export-Csv -Path $ambiguousCsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "  Ambiguous matches exported to: $ambiguousCsvPath" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  WARNING: Ambiguous matches were found by display name only." -ForegroundColor Yellow
    Write-Host "  Review these carefully — they may map to the wrong person!" -ForegroundColor Yellow
}

# ── 6. Create Missing Users (if requested) ─────────────────────────────────
if ($unmatched.Count -gt 0 -and ($CreateMissingUsers -or $CreateMissingAsGuests)) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  Creating Missing Users in Entra ID" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan

    # Prompt for password if not provided and creating member users
    if ($CreateMissingUsers -and -not $DefaultPassword) {
        $DefaultPassword = Read-Host -Prompt "Enter default password for new users" -AsSecureString
    }
    $plainPassword = if ($DefaultPassword) {
        [System.Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($DefaultPassword)
        )
    } else { "" }

    $created = @()
    $createFailed = @()

    foreach ($user in $unmatched) {
        $mail = $user.OnPrem_Mail
        $displayName = $user.OnPrem_DisplayName
        $accountName = $user.OnPrem_AccountName

        if ([string]::IsNullOrWhiteSpace($mail) -and [string]::IsNullOrWhiteSpace($displayName)) {
            Write-Host "  [SKIP] No mail or display name for: $accountName" -ForegroundColor DarkGray
            continue
        }

        if ($CreateMissingAsGuests -and -not [string]::IsNullOrWhiteSpace($mail)) {
            # Create as guest user via invitation
            try {
                Write-Host "  Creating guest: $displayName ($mail)..." -ForegroundColor Gray -NoNewline
                $invitation = New-MgInvitation `
                    -InvitedUserEmailAddress $mail `
                    -InvitedUserDisplayName $displayName `
                    -InviteRedirectUrl "https://dev.azure.com/$($config.azure.temporaryImportOrgName)" `
                    -SendInvitationMessage:$false

                $created += [PSCustomObject]@{
                    DisplayName = $displayName
                    Mail        = $mail
                    Type        = "Guest"
                    EntraId     = $invitation.InvitedUser.Id
                    Status      = "Created"
                }
                Write-Host " OK" -ForegroundColor Green
            } catch {
                Write-Host " FAILED: $($_.Exception.Message)" -ForegroundColor Red
                $createFailed += [PSCustomObject]@{
                    DisplayName = $displayName
                    Mail        = $mail
                    Error       = $_.Exception.Message
                }
            }
        } elseif ($CreateMissingUsers) {
            # Create as cloud-only member user
            # Derive UPN from account name or mail
            $upn = ""
            if (-not [string]::IsNullOrWhiteSpace($mail) -and $mail -like "*@*") {
                $localPart = $mail.Split("@")[0]
                $upn = "$localPart@$tenantDomain"
            } elseif ($accountName -match "\\(.+)$") {
                $upn = "$($Matches[1])@$tenantDomain"
            } else {
                Write-Host "  [SKIP] Cannot derive UPN for: $displayName ($accountName)" -ForegroundColor DarkGray
                continue
            }

            # Check if UPN already exists (could be a different match)
            if ($entraByUpn.ContainsKey($upn.ToLower())) {
                Write-Host "  [SKIP] UPN already exists: $upn (may be matched under different name)" -ForegroundColor DarkGray
                continue
            }

            try {
                Write-Host "  Creating user: $displayName ($upn)..." -ForegroundColor Gray -NoNewline

                $passwordProfile = @{
                    Password                      = $plainPassword
                    ForceChangePasswordNextSignIn  = $true
                }

                $newUserParams = @{
                    DisplayName       = $displayName
                    UserPrincipalName = $upn
                    MailNickname      = $upn.Split("@")[0]
                    AccountEnabled    = $true
                    PasswordProfile   = $passwordProfile
                }

                if (-not [string]::IsNullOrWhiteSpace($mail)) {
                    $newUserParams.Mail = $mail
                }

                $newUser = New-MgUser @newUserParams

                $created += [PSCustomObject]@{
                    DisplayName = $displayName
                    UPN         = $upn
                    Mail        = $mail
                    Type        = "Member"
                    EntraId     = $newUser.Id
                    Status      = "Created"
                }
                Write-Host " OK" -ForegroundColor Green
            } catch {
                Write-Host " FAILED: $($_.Exception.Message)" -ForegroundColor Red
                $createFailed += [PSCustomObject]@{
                    DisplayName = $displayName
                    UPN         = $upn
                    Mail        = $mail
                    Error       = $_.Exception.Message
                }
            }
        }
    }

    # Export creation results
    if ($created.Count -gt 0) {
        $createdCsvPath = Join-Path $exportDir "entra-users-created-$timestamp.csv"
        $created | Export-Csv -Path $createdCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ""
        Write-Host "  Created $($created.Count) users. Details: $createdCsvPath" -ForegroundColor Green
    }

    if ($createFailed.Count -gt 0) {
        $failedCsvPath = Join-Path $exportDir "entra-users-create-failed-$timestamp.csv"
        $createFailed | Export-Csv -Path $failedCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host "  Failed to create $($createFailed.Count) users. Details: $failedCsvPath" -ForegroundColor Red
    }
} elseif ($unmatched.Count -gt 0) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  ACTION REQUIRED: $($unmatched.Count) Users Not Found in Entra ID" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  These users will become HISTORICAL (no access, irreversible)." -ForegroundColor Red
    Write-Host "  Review: $unmatchedCsvPath" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  To create them as cloud-only users, re-run with:" -ForegroundColor Gray
    Write-Host "    .\02-ensure-entra-users.ps1 -CreateMissingUsers" -ForegroundColor White
    Write-Host ""
    Write-Host "  To create them as guest users, re-run with:" -ForegroundColor Gray
    Write-Host "    .\02-ensure-entra-users.ps1 -CreateMissingAsGuests" -ForegroundColor White
    Write-Host ""
    Write-Host "  Or fix Entra ID Connect sync for synced users and re-run." -ForegroundColor Gray
}

# ── Disconnect ──────────────────────────────────────────────────────────────
Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Complete. Next: Run 03-run-validate.ps1" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
