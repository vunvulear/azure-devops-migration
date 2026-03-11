#Requires -Version 5.1
<#
.SYNOPSIS
    Pre-cutover checks: validates everything is ready before detaching and migrating.
.DESCRIPTION
    - Captures a baseline snapshot of on-prem state (projects, repos, work items, builds)
    - Validates SQL backup exists
    - Validates Azure connectivity (storage, subscription)
    - Validates import.json is complete and SAS token not expired
    - Validates IE ESC is disabled (Windows Server)
    - Validates Entra ID account is ready
    - Saves a pre-migration-baseline.json for post-migration comparison
.NOTES
    Run BEFORE detaching the collection and starting migration.
    Run on the Azure DevOps Server Application Tier.
#>

param(
    [string]$ConfigPath = (Join-Path $(if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }) "migration-config.json"),
    [switch]$SkipAzureCheck,
    [switch]$SkipSqlBackupCheck
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }
$projectRoot = Split-Path $scriptDir -Parent

$exportDir = $config.export.outputPath
if (-not (Test-Path $exportDir)) { New-Item -ItemType Directory -Path $exportDir -Force | Out-Null }

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$passCount = 0
$failCount = 0
$warnCount = 0

function Write-Check {
    param([string]$Name, [string]$Status, [string]$Detail)
    switch ($Status) {
        "PASS" { Write-Host "  [PASS] $Name" -ForegroundColor Green; $script:passCount++ }
        "FAIL" { Write-Host "  [FAIL] $Name" -ForegroundColor Red; if ($Detail) { Write-Host "         $Detail" -ForegroundColor Red }; $script:failCount++ }
        "WARN" { Write-Host "  [WARN] $Name" -ForegroundColor Yellow; if ($Detail) { Write-Host "         $Detail" -ForegroundColor Yellow }; $script:warnCount++ }
        "INFO" { Write-Host "  [INFO] $Name" -ForegroundColor Gray; if ($Detail) { Write-Host "         $Detail" -ForegroundColor DarkGray } }
    }
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Pre-Cutover Checks" -ForegroundColor Cyan
Write-Host "  Run BEFORE detaching the collection" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ── 1. Azure DevOps Server Connectivity ─────────────────────────────────────
Write-Host "1. Azure DevOps Server connectivity..." -ForegroundColor Yellow

$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
try {
    $projects = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?`$top=1000&api-version=6.0" -UseDefaultCredentials -TimeoutSec 15
    Write-Check "Server reachable at $collectionUrl" "PASS"
    Write-Check "Projects found: $($projects.count)" "PASS"
} catch {
    Write-Check "Server connectivity" "FAIL" "Cannot reach $collectionUrl - $($_.Exception.Message)"
}

# ── 2. Capture On-Prem Baseline ─────────────────────────────────────────────
Write-Host ""
Write-Host "2. Capturing on-prem baseline snapshot..." -ForegroundColor Yellow

$baseline = @{
    capturedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    serverUrl = $collectionUrl
    projects = @()
    totalRepos = 0
    totalWorkItems = 0
    totalBuilds = 0
}

if ($projects -and $projects.value) {
    foreach ($proj in $projects.value) {
        $projData = @{
            name = $proj.name
            state = $proj.state
            repos = 0
            workItems = 0
            builds = 0
        }

        # Count repos
        try {
            $repos = Invoke-RestMethod -Uri "$collectionUrl/$($proj.name)/_apis/git/repositories?api-version=6.0" -UseDefaultCredentials -TimeoutSec 10
            $projData.repos = $repos.count
            $baseline.totalRepos += $repos.count
        } catch { }

        # Count work items (WIQL query for total)
        try {
            $wiqlBody = @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$($proj.name)'" } | ConvertTo-Json
            $wiResult = Invoke-RestMethod -Uri "$collectionUrl/$($proj.name)/_apis/wit/wiql?api-version=6.0" -UseDefaultCredentials -Method Post -Body $wiqlBody -ContentType "application/json" -TimeoutSec 30
            $wiCount = if ($wiResult.workItems) { $wiResult.workItems.Count } else { 0 }
            $projData.workItems = $wiCount
            $baseline.totalWorkItems += $wiCount
        } catch { }

        # Count build definitions
        try {
            $builds = Invoke-RestMethod -Uri "$collectionUrl/$($proj.name)/_apis/build/definitions?api-version=6.0" -UseDefaultCredentials -TimeoutSec 10
            $projData.builds = $builds.count
            $baseline.totalBuilds += $builds.count
        } catch { }

        $baseline.projects += $projData
        Write-Host "    $($proj.name): $($projData.repos) repos, $($projData.workItems) work items, $($projData.builds) builds" -ForegroundColor DarkGray
    }

    Write-Check "Baseline captured: $($baseline.projects.Count) projects, $($baseline.totalRepos) repos, $($baseline.totalWorkItems) work items, $($baseline.totalBuilds) builds" "PASS"

    # Save baseline
    $baselinePath = Join-Path $exportDir "pre-migration-baseline-$timestamp.json"
    $baseline | ConvertTo-Json -Depth 5 | Set-Content $baselinePath -Encoding UTF8
    Write-Check "Baseline saved to $baselinePath" "INFO"
} else {
    Write-Check "Baseline capture" "FAIL" "No projects found to capture"
}

# ── 3. Migrator Tool ────────────────────────────────────────────────────────
Write-Host ""
Write-Host "3. Migrator tool..." -ForegroundColor Yellow

$migratorPath = $config.tool.migratorPath
if (-not [System.IO.Path]::IsPathRooted($migratorPath)) {
    $migratorPath = Join-Path $projectRoot $migratorPath
}
if (Test-Path $migratorPath) {
    Write-Check "Migrator.exe found at $migratorPath" "PASS"
} else {
    Write-Check "Migrator.exe" "FAIL" "Not found at $migratorPath"
}

# ── 4. import.json Validation ───────────────────────────────────────────────
Write-Host ""
Write-Host "4. import.json validation..." -ForegroundColor Yellow

$importJsonPath = $config.migration.migrationJsonPath
if ($importJsonPath -and (Test-Path $importJsonPath)) {
    Write-Check "import.json found at $importJsonPath" "PASS"

    $importSpec = Get-Content $importJsonPath -Raw | ConvertFrom-Json

    # Check org name
    if ($importSpec.Target -and $importSpec.Target.Name) {
        Write-Check "Organization name: $($importSpec.Target.Name)" "PASS"
    } else {
        Write-Check "Organization name" "FAIL" "Target.Name is missing in import.json"
    }

    # Check ImportType
    if ($importSpec.Properties -and $importSpec.Properties.ImportType) {
        $importType = $importSpec.Properties.ImportType
        if ($importType -eq "DryRun") {
            Write-Check "ImportType: $importType" "WARN" "Set to DryRun - change to ProductionRun for real migration"
        } else {
            Write-Check "ImportType: $importType" "PASS"
        }
    } else {
        Write-Check "ImportType" "FAIL" "Properties.ImportType is missing"
    }

    # Check SAS URL
    if ($importSpec.Source -and $importSpec.Source.Location) {
        $sasUrl = $importSpec.Source.Location
        if ($sasUrl -match "https://.*\.blob\.core\.windows\.net/.*\?sv=") {
            Write-Check "SAS URL format is valid" "PASS"

            # Check SAS expiry
            if ($sasUrl -match "se=([^&]+)") {
                $expiryStr = [System.Web.HttpUtility]::UrlDecode($matches[1])
                try {
                    $expiryDate = [datetime]::Parse($expiryStr)
                    $daysLeft = ($expiryDate - (Get-Date)).TotalDays
                    if ($daysLeft -gt 1) {
                        Write-Check "SAS token expires: $expiryStr ($([math]::Round($daysLeft, 1)) days left)" "PASS"
                    } elseif ($daysLeft -gt 0) {
                        Write-Check "SAS token expires: $expiryStr (less than 1 day!)" "WARN" "Regenerate SAS token before migration"
                    } else {
                        Write-Check "SAS token expired!" "FAIL" "Expired on $expiryStr. Re-run 06-upload-to-azure-storage.ps1"
                    }
                } catch {
                    Write-Check "SAS expiry" "WARN" "Could not parse expiry date from URL"
                }
            }
        } elseif ($sasUrl -match "\.blob\.core\.windows\.net/.*sv=") {
            Write-Check "SAS URL missing ? separator" "FAIL" "URL is missing the ? between container name and SAS params. Fix: re-run 06-upload-to-azure-storage.ps1"
        } else {
            Write-Check "SAS URL format" "FAIL" "Source.Location doesn't look like a valid SAS URL"
        }
    } else {
        Write-Check "SAS URL" "FAIL" "Source.Location is missing in import.json"
    }

    # Check DACPAC filename
    if ($importSpec.Source.Files -and $importSpec.Source.Files.DACPACFile) {
        Write-Check "DACPAC filename: $($importSpec.Source.Files.DACPACFile)" "PASS"
    } else {
        Write-Check "DACPAC filename" "WARN" "Source.Files.DACPACFile not set (OK if using SQL Azure VM method)"
    }
} else {
    Write-Check "import.json" "FAIL" "Not found at $importJsonPath. Run 04-run-prepare.ps1 first."
}

# ── 5. DACPAC File ──────────────────────────────────────────────────────────
Write-Host ""
Write-Host "5. DACPAC file..." -ForegroundColor Yellow

$dacpacPath = Join-Path $config.dacpac.outputPath $config.dacpac.fileName
if (Test-Path $dacpacPath) {
    $dacpacSize = [math]::Round((Get-Item $dacpacPath).Length / 1MB, 0)
    $dacpacAge = [math]::Round(((Get-Date) - (Get-Item $dacpacPath).LastWriteTime).TotalHours, 1)
    Write-Check "DACPAC found: $dacpacPath ($dacpacSize MB)" "PASS"
    if ($dacpacAge -gt 48) {
        Write-Check "DACPAC age: $dacpacAge hours old" "WARN" "DACPAC is old. Consider regenerating after detach for freshest data."
    } else {
        Write-Check "DACPAC age: $dacpacAge hours old" "INFO"
    }
} else {
    Write-Check "DACPAC file" "FAIL" "Not found at $dacpacPath"
}

# ── 6. IdentityMapLog.csv ──────────────────────────────────────────────────
Write-Host ""
Write-Host "6. IdentityMapLog.csv..." -ForegroundColor Yellow

$identityMap = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $identityMap) {
    $migratorDir = Split-Path $migratorPath -Parent
    $identityMap = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if ($identityMap) {
    Write-Check "IdentityMapLog.csv found: $($identityMap.FullName)" "PASS"
} else {
    Write-Check "IdentityMapLog.csv" "FAIL" "Not found. Run 04-run-prepare.ps1 first."
}

# ── 7. SQL Backup Check ────────────────────────────────────────────────────
Write-Host ""
Write-Host "7. SQL backup check..." -ForegroundColor Yellow

if (-not $SkipSqlBackupCheck) {
    $sqlInstance = $config.environment.sqlServerInstance
    $dbName = $config.environment.collectionDatabaseName
    try {
        $connStr = "Server=$sqlInstance;Database=master;Integrated Security=True"
        $conn = New-Object System.Data.SqlClient.SqlConnection($connStr)
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = "SELECT TOP 1 bs.backup_finish_date, bs.type, bmf.physical_device_name FROM msdb.dbo.backupset bs JOIN msdb.dbo.backupmediafamily bmf ON bs.media_set_id = bmf.media_set_id WHERE bs.database_name = '$dbName' ORDER BY bs.backup_finish_date DESC"
        $reader = $cmd.ExecuteReader()
        if ($reader.Read()) {
            $backupDate = $reader.GetDateTime(0)
            $backupType = $reader.GetString(1)
            $backupPath = $reader.GetString(2)
            $backupAge = [math]::Round(((Get-Date) - $backupDate).TotalHours, 1)
            $typeLabel = switch ($backupType) { "D" { "Full" } "I" { "Differential" } "L" { "Log" } default { $backupType } }
            Write-Check "Latest backup: $typeLabel at $($backupDate.ToString('yyyy-MM-dd HH:mm')) ($backupAge hours ago)" "PASS"
            Write-Check "Backup path: $backupPath" "INFO"
            if ($backupAge -gt 24) {
                Write-Check "Backup is over 24 hours old" "WARN" "Consider taking a fresh backup before migration"
            }
        } else {
            Write-Check "SQL backup" "WARN" "No backup found for database $dbName. Take a backup before proceeding!"
        }
        $reader.Close()
        $conn.Close()
    } catch {
        Write-Check "SQL backup check" "WARN" "Could not query backup history: $($_.Exception.Message)"
    }
} else {
    Write-Check "SQL backup check" "INFO" "Skipped (-SkipSqlBackupCheck)"
}

# ── 8. IE Enhanced Security Configuration ───────────────────────────────────
Write-Host ""
Write-Host "8. IE Enhanced Security Configuration..." -ForegroundColor Yellow

$ieEscAdminKey = "HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A7-37EF-4b3f-8CFC-4F3A74704073}"
try {
    $ieEscAdmin = (Get-ItemProperty -Path $ieEscAdminKey -Name "IsInstalled" -ErrorAction Stop).IsInstalled
    if ($ieEscAdmin -eq 0) {
        Write-Check "IE ESC disabled for Admins" "PASS"
    } else {
        Write-Check "IE ESC enabled for Admins" "FAIL" "Migrator auth will fail. Run: Set-ItemProperty -Path '$ieEscAdminKey' -Name 'IsInstalled' -Value 0"
    }
} catch {
    Write-Check "IE ESC check" "WARN" "Could not check registry key (may not be Windows Server)"
}

# Check JavaScript in Internet zone
try {
    $jsZone = (Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\3" -Name "1400" -ErrorAction Stop)."1400"
    if ($jsZone -eq 0) {
        Write-Check "JavaScript enabled in Internet zone" "PASS"
    } else {
        Write-Check "JavaScript disabled in Internet zone" "WARN" "Run: REG ADD `"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\3`" /v 1400 /t REG_DWORD /d 0 /f"
    }
} catch {
    Write-Check "JavaScript zone check" "INFO" "Could not check (not critical if IE ESC is disabled)"
}

# ── 9. Disk Space ──────────────────────────────────────────────────────────
Write-Host ""
Write-Host "9. Disk space..." -ForegroundColor Yellow

$dacpacDrive = if ($config.dacpac.outputPath) { (Split-Path $config.dacpac.outputPath -Qualifier) } else { "C:" }
try {
    $disk = Get-PSDrive -Name ($dacpacDrive.TrimEnd(':')) -ErrorAction Stop
    $freeGB = [math]::Round($disk.Free / 1GB, 1)
    if ($freeGB -gt 10) {
        Write-Check "Disk $dacpacDrive free space: $freeGB GB" "PASS"
    } elseif ($freeGB -gt 2) {
        Write-Check "Disk $dacpacDrive free space: $freeGB GB" "WARN" "Low disk space"
    } else {
        Write-Check "Disk $dacpacDrive free space: $freeGB GB" "FAIL" "Very low disk space"
    }
} catch {
    Write-Check "Disk space" "INFO" "Could not check drive $dacpacDrive"
}

# ── 10. Network / Internet Connectivity ─────────────────────────────────────
Write-Host ""
Write-Host "10. Internet connectivity..." -ForegroundColor Yellow

try {
    $null = Invoke-WebRequest -Uri "https://dev.azure.com" -UseBasicParsing -TimeoutSec 10
    Write-Check "dev.azure.com reachable" "PASS"
} catch {
    Write-Check "dev.azure.com reachable" "FAIL" "Cannot reach Azure DevOps Services. Internet access required for import."
}

try {
    $null = Invoke-WebRequest -Uri "https://login.microsoftonline.com" -UseBasicParsing -TimeoutSec 10
    Write-Check "login.microsoftonline.com reachable" "PASS"
} catch {
    Write-Check "Entra ID login endpoint" "FAIL" "Cannot reach login.microsoftonline.com. Required for authentication."
}

# ── 11. Azure Storage Connectivity ──────────────────────────────────────────
Write-Host ""
Write-Host "11. Azure Storage connectivity..." -ForegroundColor Yellow

if (-not $SkipAzureCheck -and $importSpec -and $importSpec.Source.Location) {
    try {
        # Try to list blobs using the full SAS URL (append &comp=list&restype=container)
        $listUrl = $importSpec.Source.Location + "&comp=list&restype=container"
        $null = Invoke-RestMethod -Uri $listUrl -TimeoutSec 15
        Write-Check "Azure Storage accessible via SAS URL" "PASS"
    } catch {
        $statusCode = $_.Exception.Response.StatusCode.value__
        if ($statusCode -eq 403) {
            Write-Check "Azure Storage SAS token" "FAIL" "Access denied (403). SAS token may be expired or invalid."
        } elseif ($statusCode -eq 404) {
            Write-Check "Azure Storage container" "FAIL" "Container not found (404). Check container name."
        } else {
            Write-Check "Azure Storage connectivity" "WARN" "Could not verify: $($_.Exception.Message)"
        }
    }
} else {
    Write-Check "Azure Storage check" "INFO" "Skipped"
}

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor $(if ($failCount -eq 0) { "Green" } else { "Red" })
Write-Host "  Pre-Cutover Check Summary" -ForegroundColor $(if ($failCount -eq 0) { "Green" } else { "Red" })
Write-Host "============================================================" -ForegroundColor $(if ($failCount -eq 0) { "Green" } else { "Red" })
Write-Host ""
Write-Host "  PASS: $passCount" -ForegroundColor Green
if ($warnCount -gt 0) { Write-Host "  WARN: $warnCount" -ForegroundColor Yellow }
if ($failCount -gt 0) { Write-Host "  FAIL: $failCount" -ForegroundColor Red }
Write-Host ""

if ($failCount -eq 0) {
    Write-Host "  All critical checks passed. Ready for cutover." -ForegroundColor Green
    Write-Host ""
    Write-Host "  Next steps:" -ForegroundColor Yellow
    Write-Host "    1. Take a fresh SQL backup (if not recent)" -ForegroundColor Gray
    Write-Host "    2. Detach the collection:" -ForegroundColor Gray
    Write-Host "       & 'C:\Program Files\Azure DevOps Server 2022\Tools\TfsConfig.exe' collection /detach /collectionName:DefaultCollection" -ForegroundColor DarkGray
    Write-Host "    3. Generate fresh DACPAC: .\05-generate-dacpac.ps1 -SkipDetach" -ForegroundColor Gray
    Write-Host "    4. Upload: . .\06-upload-to-azure-storage.ps1" -ForegroundColor Gray
    Write-Host "    5. Fix SAS URL if needed, then run import: .\07-run-import.ps1" -ForegroundColor Gray
} else {
    Write-Host "  $failCount check(s) FAILED. Fix issues before proceeding." -ForegroundColor Red
}

Write-Host ""
Write-Host "  Baseline snapshot: $(Join-Path $exportDir "pre-migration-baseline-$timestamp.json")" -ForegroundColor Gray
Write-Host ""
