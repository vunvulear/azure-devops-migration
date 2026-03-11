#Requires -Version 5.1
#Requires -Modules Az.Accounts, Az.Storage
<#
.SYNOPSIS
    Prepares everything for production migration: detach, fresh DACPAC, upload, SAS, set ProductionRun.
.DESCRIPTION
    Orchestrates the full Phase 3 + Phase 5 prep in one script:
    1. Detaches the collection (with confirmation)
    2. Generates a fresh DACPAC from the detached database
    3. Uploads DACPAC + IdentityMapLog.csv to Azure Storage
    4. Generates a fresh SAS token
    5. Updates migration.json with SAS token, DACPAC filename, ImportType=ProductionRun
.NOTES
    WARNING: Detaching takes the collection OFFLINE for all users.
    This is the point of no return for on-prem access.
#>

param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot) "scripts\migration-config.json"),
    [switch]$SkipDetach,
    [switch]$SkipDacpac,
    [switch]$SkipUpload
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
    Write-Error "Production state file not found. Run 01-preflight-check.ps1 first."
}
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$prodDir = $state.prodDir

$sqlInstance = $config.environment.sqlServerInstance
$collectionDb = $config.environment.collectionDatabaseName
$collectionName = $config.environment.collectionName
$sqlPackagePath = $config.tool.sqlPackagePath
$dacpacOutputDir = $config.dacpac.outputPath
$dacpacFileName = $config.dacpac.fileName
$dacpacFullPath = Join-Path $dacpacOutputDir $dacpacFileName
$migrationJsonPath = $config.migration.migrationJsonPath

Write-Host "============================================================" -ForegroundColor Red
Write-Host "  PRODUCTION: Prepare Infrastructure" -ForegroundColor Red
Write-Host "============================================================" -ForegroundColor Red
Write-Host ""
Write-Host "  SQL Instance:    $sqlInstance" -ForegroundColor Gray
Write-Host "  Collection:      $collectionName ($collectionDb)" -ForegroundColor Gray
Write-Host "  DACPAC output:   $dacpacFullPath" -ForegroundColor Gray
Write-Host "  Storage:         $($config.azure.storageAccountName) / $($config.azure.storageContainerName)" -ForegroundColor Gray
Write-Host "  migration.json:  $migrationJsonPath" -ForegroundColor Gray
Write-Host ""

$stepTimings = @{}

# ══════════════════════════════════════════════════════════════════════════════
# STEP 1: DETACH COLLECTION
# ══════════════════════════════════════════════════════════════════════════════

if (-not $SkipDetach) {
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Red
    Write-Host "  STEP 1: DETACH COLLECTION" -ForegroundColor Red
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Red
    Write-Host ""
    Write-Host "  This takes the collection OFFLINE for ALL users." -ForegroundColor Red
    Write-Host "  Nobody can access Azure DevOps Server until reattached." -ForegroundColor Red
    Write-Host ""

    $detachConfirm = Read-Host "  Type 'DETACH' to confirm detaching '$collectionName'"
    if ($detachConfirm -ne "DETACH") {
        Write-Host "  Aborted. Collection NOT detached." -ForegroundColor Yellow
        exit 1
    }

    $stepStart = Get-Date

    # Find TfsConfig.exe
    $tfsConfigPaths = @(
        "${env:ProgramFiles}\Azure DevOps Server 2022\Tools\TfsConfig.exe",
        "${env:ProgramFiles}\Azure DevOps Server 2020\Tools\TfsConfig.exe"
    )
    $tfsConfig = $tfsConfigPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

    if ($tfsConfig) {
        Write-Host "  Detaching via TfsConfig: $tfsConfig" -ForegroundColor Yellow
        & $tfsConfig collection /detach /collectionName:$collectionName
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  TfsConfig returned exit code: $LASTEXITCODE" -ForegroundColor Red
            Write-Host "  Try detaching manually via Admin Console." -ForegroundColor Yellow
            $null = Read-Host "  Press Enter after manually detaching"
        } else {
            Write-Host "  Collection detached successfully." -ForegroundColor Green
        }
    } else {
        Write-Host "  TfsConfig.exe not found. Detach manually:" -ForegroundColor Yellow
        Write-Host "    Admin Console > Team Project Collections > $collectionName > Detach" -ForegroundColor Gray
        $null = Read-Host "  Press Enter after manually detaching the collection"
    }

    $stepTimings["detach"] = ((Get-Date) - $stepStart).ToString('hh\:mm\:ss')
    Write-Host "  Detach duration: $($stepTimings['detach'])" -ForegroundColor DarkGray
} else {
    Write-Host "  STEP 1: Skipping detach (-SkipDetach). Assumed already detached." -ForegroundColor DarkGray
}

# ══════════════════════════════════════════════════════════════════════════════
# STEP 2: GENERATE FRESH DACPAC
# ══════════════════════════════════════════════════════════════════════════════

if (-not $SkipDacpac) {
    Write-Host ""
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host "  STEP 2: GENERATE FRESH DACPAC" -ForegroundColor Yellow
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host ""

    if (-not (Test-Path $sqlPackagePath)) {
        Write-Error "SqlPackage.exe not found at: $sqlPackagePath"
    }

    if (-not (Test-Path $dacpacOutputDir)) {
        New-Item -Path $dacpacOutputDir -ItemType Directory -Force | Out-Null
    }

    # Delete old DACPAC if exists
    if (Test-Path $dacpacFullPath) {
        Write-Host "  Removing previous DACPAC: $dacpacFullPath" -ForegroundColor DarkGray
        Remove-Item $dacpacFullPath -Force
    }

    $connBase = "Data Source=$sqlInstance;Initial Catalog=$collectionDb;TrustServerCertificate=True"
    if ($config.sqlAuth -and $config.sqlAuth.mode -eq 'SqlAuthentication') {
        $connString = "$connBase;User Id=$($config.sqlAuth.username);Password=$($config.sqlAuth.password)"
    } else {
        $connString = "$connBase;Integrated Security=True"
    }

    $sqlPackageArgs = @(
        "/sourceconnectionstring:`"$connString`"",
        "/targetFile:`"$dacpacFullPath`"",
        "/action:extract",
        "/p:ExtractAllTableData=true",
        "/p:IgnoreUserLoginMappings=true",
        "/p:IgnorePermissions=true",
        "/p:Storage=Memory"
    )

    Write-Host "  Generating DACPAC (this may take a long time)..." -ForegroundColor Yellow
    Write-Host "  Command: SqlPackage.exe $($sqlPackageArgs -join ' ')" -ForegroundColor DarkGray
    Write-Host ""

    $stepStart = Get-Date

    & $sqlPackagePath @sqlPackageArgs

    if ($LASTEXITCODE -ne 0) {
        Write-Error "SqlPackage.exe failed with exit code: $LASTEXITCODE"
    }

    $stepTimings["dacpac"] = ((Get-Date) - $stepStart).ToString('hh\:mm\:ss')

    if (Test-Path $dacpacFullPath) {
        $dacpacSizeMB = [math]::Round((Get-Item $dacpacFullPath).Length / 1MB, 0)
        Write-Host "  DACPAC created: $dacpacFullPath ($dacpacSizeMB MB)" -ForegroundColor Green
        Write-Host "  Duration: $($stepTimings['dacpac'])" -ForegroundColor DarkGray
    } else {
        Write-Error "DACPAC was not created. Check SqlPackage output."
    }
} else {
    Write-Host ""
    Write-Host "  STEP 2: Skipping DACPAC generation (-SkipDacpac)." -ForegroundColor DarkGray
    if (Test-Path $dacpacFullPath) {
        $dacpacSizeMB = [math]::Round((Get-Item $dacpacFullPath).Length / 1MB, 0)
        Write-Host "  Using existing DACPAC: $dacpacFullPath ($dacpacSizeMB MB)" -ForegroundColor DarkGray
    } else {
        Write-Error "No DACPAC found at $dacpacFullPath and -SkipDacpac was specified."
    }
}

# ══════════════════════════════════════════════════════════════════════════════
# STEP 3: UPLOAD TO AZURE STORAGE + GENERATE SAS
# ══════════════════════════════════════════════════════════════════════════════

if (-not $SkipUpload) {
    Write-Host ""
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host "  STEP 3: UPLOAD TO AZURE STORAGE + GENERATE SAS TOKEN" -ForegroundColor Yellow
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
    Write-Host ""

    $subscriptionId = $config.azure.subscriptionId
    $resourceGroup = $config.azure.resourceGroupName
    $storageAccountName = $config.azure.storageAccountName
    $containerName = $config.azure.storageContainerName

    # Connect to Azure
    Write-Host "  Connecting to Azure..." -ForegroundColor Gray
    $context = Get-AzContext -ErrorAction SilentlyContinue
    if (-not $context -or $context.Subscription.Id -ne $subscriptionId) {
        Connect-AzAccount -Subscription $subscriptionId
    } else {
        Set-AzContext -Subscription $subscriptionId | Out-Null
    }

    $storageAccount = Get-AzStorageAccount -ResourceGroupName $resourceGroup -Name $storageAccountName
    $storageContext = $storageAccount.Context

    # Upload DACPAC
    $stepStart = Get-Date
    Write-Host "  Uploading DACPAC ($dacpacSizeMB MB)..." -ForegroundColor Yellow
    Set-AzStorageBlobContent -File $dacpacFullPath -Container $containerName -Blob $dacpacFileName -Context $storageContext -Force | Out-Null
    Write-Host "  DACPAC uploaded." -ForegroundColor Green

    # Upload Identity Map
    $identityMapFile = Get-ChildItem -Path $config.export.outputPath -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $identityMapFile) {
        $migratorDir = Split-Path $config.tool.migratorPath -Parent
        $identityMapFile = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    if ($identityMapFile) {
        Write-Host "  Uploading IdentityMapLog.csv..." -ForegroundColor Gray
        Set-AzStorageBlobContent -File $identityMapFile.FullName -Container $containerName -Blob "IdentityMapLog.csv" -Context $storageContext -Force | Out-Null
        Write-Host "  IdentityMapLog.csv uploaded." -ForegroundColor Green
    }

    $stepTimings["upload"] = ((Get-Date) - $stepStart).ToString('hh\:mm\:ss')
    Write-Host "  Upload duration: $($stepTimings['upload'])" -ForegroundColor DarkGray

    # Generate fresh SAS token (7-day expiry)
    Write-Host "  Generating SAS token..." -ForegroundColor Gray
    $sasExpiry = (Get-Date).AddDays(7)
    $sasToken = New-AzStorageContainerSASToken -Name $containerName -Context $storageContext -Permission rl -ExpiryTime $sasExpiry
    Write-Host "  SAS token generated (expires: $($sasExpiry.ToString('yyyy-MM-dd HH:mm')))" -ForegroundColor Green

    # Save SAS to production dir
    $sasToken | Out-File -FilePath (Join-Path $prodDir "sas-token.txt") -Encoding UTF8
} else {
    Write-Host ""
    Write-Host "  STEP 3: Skipping upload (-SkipUpload). Using existing storage contents." -ForegroundColor DarkGray

    # Read existing SAS from export dir
    $existingSas = Join-Path $config.export.outputPath "sas-token.txt"
    if (Test-Path $existingSas) {
        $sasToken = (Get-Content $existingSas -Raw).Trim()
        Write-Host "  Using existing SAS token from: $existingSas" -ForegroundColor DarkGray
    } else {
        Write-Error "No SAS token found and -SkipUpload was specified. Run without -SkipUpload or provide a SAS token."
    }
}

# ══════════════════════════════════════════════════════════════════════════════
# STEP 4: UPDATE migration.json FOR PRODUCTION
# ══════════════════════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
Write-Host "  STEP 4: UPDATE migration.json FOR PRODUCTION" -ForegroundColor Yellow
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Yellow
Write-Host ""

$migSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json

# Set ImportType to ProductionRun
$previousType = if ($migSpec.Properties -and $migSpec.Properties.ImportType) { $migSpec.Properties.ImportType } else { $null }
if (-not $migSpec.Properties) {
    $migSpec | Add-Member -NotePropertyName "Properties" -NotePropertyValue ([PSCustomObject]@{ ImportType = "ProductionRun" }) -Force
} else {
    $migSpec.Properties.ImportType = "ProductionRun"
}
Write-Host "  ImportType: $previousType -> ProductionRun" -ForegroundColor Yellow

# Update SAS token
if ($sasToken -and $migSpec.Source -and $migSpec.Source.Location) {
    if ($migSpec.Source.Location.PSObject.Properties['SASToken']) {
        $migSpec.Source.Location.SASToken = $sasToken
    } else {
        $migSpec.Source.Location | Add-Member -NotePropertyName "SASToken" -NotePropertyValue $sasToken -Force
    }
    Write-Host "  SAS token: updated" -ForegroundColor Green
}

# Update DACPAC filename
if ($migSpec.Source -and $migSpec.Source.Files -and $migSpec.Source.Files.PSObject.Properties['DACPACFile']) {
    $migSpec.Source.Files.DACPACFile = $dacpacFileName
    Write-Host "  DACPAC file: $dacpacFileName" -ForegroundColor Green
}

# Set organization name to the desired (final) name
$orgName = $config.azure.desiredOrgName
if (-not [string]::IsNullOrWhiteSpace($orgName) -and $migSpec.Target) {
    $migSpec.Target.Name = $orgName
    Write-Host "  Organization: $orgName" -ForegroundColor Green
}

# Save
$migSpec | ConvertTo-Json -Depth 10 | Set-Content $migrationJsonPath -Encoding UTF8
Write-Host "  Saved: $migrationJsonPath" -ForegroundColor Green

# Save a copy to production dir
$prodMigrationJson = Join-Path $prodDir "migration-production.json"
$migSpec | ConvertTo-Json -Depth 10 | Set-Content $prodMigrationJson -Encoding UTF8
Write-Host "  Backup: $prodMigrationJson" -ForegroundColor DarkGray

# ── Update State ────────────────────────────────────────────────────────────
$state | Add-Member -NotePropertyName "detachTime" -NotePropertyValue ($stepTimings["detach"]) -Force
$state | Add-Member -NotePropertyName "dacpacTime" -NotePropertyValue ($stepTimings["dacpac"]) -Force
$state | Add-Member -NotePropertyName "uploadTime" -NotePropertyValue ($stepTimings["upload"]) -Force
$state | Add-Member -NotePropertyName "prodMigrationJson" -NotePropertyValue $prodMigrationJson -Force
$state | Add-Member -NotePropertyName "orgName" -NotePropertyValue $orgName -Force
$state | ConvertTo-Json -Depth 5 | Set-Content $stateFile -Encoding UTF8

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Production Preparation Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Detach:   $(if ($stepTimings['detach']) { $stepTimings['detach'] } else { 'skipped' })" -ForegroundColor Gray
Write-Host "  DACPAC:   $(if ($stepTimings['dacpac']) { $stepTimings['dacpac'] } else { 'skipped' })" -ForegroundColor Gray
Write-Host "  Upload:   $(if ($stepTimings['upload']) { $stepTimings['upload'] } else { 'skipped' })" -ForegroundColor Gray
Write-Host ""
Write-Host "  migration.json configured for ProductionRun." -ForegroundColor Green
Write-Host "  Organization: $orgName" -ForegroundColor Green
Write-Host ""
Write-Host "  Next: Run 03-execute-production.ps1" -ForegroundColor Yellow
Write-Host "  An Entra ID sign-in window will appear." -ForegroundColor Yellow
Write-Host "  Sign in with: $($config.identity.organizationOwnerAccount)" -ForegroundColor Yellow
