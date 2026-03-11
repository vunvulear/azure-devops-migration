#Requires -Version 5.1
#Requires -Modules Az.Accounts, Az.Storage, Az.Resources
<#
.SYNOPSIS
    Creates Azure Storage Account, uploads DACPAC and IdentityMapLog.csv, generates SAS token.
.DESCRIPTION
    - Creates a resource group and storage account in the target region (if they don't exist)
    - Creates a blob container
    - Uploads the DACPAC file and IdentityMapLog.csv
    - Generates a SAS token with Read+List permissions (7-day expiry)
    - Updates migration.json with the SAS token and DACPAC filename
.NOTES
    Corresponds to execution/phase-3-prepare-infra.md (Steps 3-5)
    Requires Az PowerShell modules:
      Install-Module Az.Accounts -Scope CurrentUser
      Install-Module Az.Storage -Scope CurrentUser
      Install-Module Az.Resources -Scope CurrentUser
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json"),
    [switch]$SkipUploadDacpac
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$subscriptionId = $config.azure.subscriptionId
$resourceGroup = $config.azure.resourceGroupName
$storageAccountName = $config.azure.storageAccountName
$containerName = $config.azure.storageContainerName
$targetRegion = $config.azure.targetRegion
$dacpacPath = Join-Path $config.dacpac.outputPath $config.dacpac.fileName
$exportDir = $config.export.outputPath

# Map migration region codes to Azure location names
$regionMap = @{
    "CUS" = "centralus"
    "WEU" = "westeurope"
    "AUE" = "australiaeast"
    "SBR" = "brazilsouth"
    "IND" = "southindia"
    "CCA" = "canadacentral"
    "SEA" = "southeastasia"
}
$azureLocation = $regionMap[$targetRegion]
if (-not $azureLocation) {
    Write-Error "Unknown region code: $targetRegion. Supported: $($regionMap.Keys -join ', ')"
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Phase 3b: Azure Storage Setup & Upload" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Subscription:     $subscriptionId" -ForegroundColor Gray
Write-Host "  Resource Group:   $resourceGroup" -ForegroundColor Gray
Write-Host "  Storage Account:  $storageAccountName" -ForegroundColor Gray
Write-Host "  Container:        $containerName" -ForegroundColor Gray
Write-Host "  Azure Location:   $azureLocation ($targetRegion)" -ForegroundColor Gray
Write-Host "  DACPAC:           $dacpacPath" -ForegroundColor Gray
Write-Host ""

# ── Validate inputs ─────────────────────────────────────────────────────────
if ([string]::IsNullOrWhiteSpace($subscriptionId)) {
    Write-Error "azure.subscriptionId is not set in migration-config.json"
}

if (-not $SkipUploadDacpac -and -not (Test-Path $dacpacPath)) {
    Write-Error "DACPAC file not found at: $dacpacPath`nRun 05-generate-dacpac.ps1 first."
}

# Find IdentityMapLog.csv
$identityMapPath = Get-ChildItem -Path $exportDir -Filter "IdentityMapLog.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $identityMapPath) {
    # Also check the Migrator tool directory
    $projectRoot = Split-Path $PSScriptRoot -Parent
    $migratorResolved = if ([System.IO.Path]::IsPathRooted($config.tool.migratorPath)) { $config.tool.migratorPath } else { Join-Path $projectRoot $config.tool.migratorPath }
    $migratorDir = Split-Path $migratorResolved -Parent
    $identityMapPath = Get-ChildItem -Path $migratorDir -Filter "IdentityMapLog.csv" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}
if (-not $identityMapPath) {
    Write-Error "IdentityMapLog.csv not found in $exportDir or Migrator directory.`nRun 04-run-prepare.ps1 first."
}
Write-Host "  Identity Map:     $($identityMapPath.FullName)" -ForegroundColor Gray

# ── Connect to Azure ────────────────────────────────────────────────────────
Write-Host ""
Write-Host "1. Connecting to Azure..." -ForegroundColor Yellow

$context = Get-AzContext -ErrorAction SilentlyContinue
if (-not $context -or $context.Subscription.Id -ne $subscriptionId) {
    $tenantId = $config.azure.tenantId
    if ($tenantId) {
        Connect-AzAccount -TenantId $tenantId -Subscription $subscriptionId
    } else {
        Connect-AzAccount -Subscription $subscriptionId
    }
} else {
    Write-Host "  Already connected as: $($context.Account.Id)" -ForegroundColor Gray
    Set-AzContext -Subscription $subscriptionId | Out-Null
}
Write-Host "  Subscription: $($(Get-AzContext).Subscription.Name)" -ForegroundColor Green

# ── Create Resource Group ───────────────────────────────────────────────────
Write-Host ""
Write-Host "2. Ensuring resource group exists..." -ForegroundColor Yellow

$rg = Get-AzResourceGroup -Name $resourceGroup -ErrorAction SilentlyContinue
if (-not $rg) {
    $rg = New-AzResourceGroup -Name $resourceGroup -Location $azureLocation
    Write-Host "  Created resource group: $resourceGroup in $azureLocation" -ForegroundColor Green
} else {
    Write-Host "  Resource group exists: $resourceGroup" -ForegroundColor Gray
}

# ── Create Storage Account ──────────────────────────────────────────────────
Write-Host ""
Write-Host "3. Ensuring storage account exists..." -ForegroundColor Yellow

$storageAccount = Get-AzStorageAccount -ResourceGroupName $resourceGroup -Name $storageAccountName -ErrorAction SilentlyContinue
if (-not $storageAccount) {
    Write-Host "  Creating storage account: $storageAccountName in $azureLocation..." -ForegroundColor Gray
    $storageAccount = New-AzStorageAccount `
        -ResourceGroupName $resourceGroup `
        -Name $storageAccountName `
        -Location $azureLocation `
        -SkuName Standard_LRS `
        -Kind StorageV2 `
        -AllowBlobPublicAccess $false
    Write-Host "  Created storage account: $storageAccountName" -ForegroundColor Green
} else {
    Write-Host "  Storage account exists: $storageAccountName" -ForegroundColor Gray
    # Verify the location matches
    if ($storageAccount.PrimaryLocation -ne $azureLocation) {
        Write-Host "  WARNING: Storage account is in '$($storageAccount.PrimaryLocation)' but target region is '$azureLocation'!" -ForegroundColor Red
        Write-Host "  The storage MUST be in the same region as the target Azure DevOps org." -ForegroundColor Red
    }
}

$storageContext = $storageAccount.Context

# ── Create Blob Container ──────────────────────────────────────────────────
Write-Host ""
Write-Host "4. Ensuring blob container exists..." -ForegroundColor Yellow

$container = Get-AzStorageContainer -Name $containerName -Context $storageContext -ErrorAction SilentlyContinue
if (-not $container) {
    $container = New-AzStorageContainer -Name $containerName -Context $storageContext -Permission Off
    Write-Host "  Created container: $containerName" -ForegroundColor Green
} else {
    Write-Host "  Container exists: $containerName" -ForegroundColor Gray
}

# ── Upload Files ────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "5. Uploading files..." -ForegroundColor Yellow

if (-not $SkipUploadDacpac) {
    $dacpacFile = Get-Item $dacpacPath
    $dacpacSizeMB = [math]::Round($dacpacFile.Length / 1MB, 0)
    Write-Host "  Uploading DACPAC ($dacpacSizeMB MB)... This may take a while." -ForegroundColor Gray

    $uploadStart = Get-Date
    Set-AzStorageBlobContent `
        -File $dacpacPath `
        -Container $containerName `
        -Blob $config.dacpac.fileName `
        -Context $storageContext `
        -Force | Out-Null
    $uploadDuration = (Get-Date) - $uploadStart
    Write-Host "  DACPAC uploaded in $($uploadDuration.ToString('hh\:mm\:ss'))." -ForegroundColor Green
} else {
    Write-Host "  Skipping DACPAC upload (-SkipUploadDacpac)." -ForegroundColor DarkGray
}

Write-Host "  Uploading IdentityMapLog.csv..." -ForegroundColor Gray
Set-AzStorageBlobContent `
    -File $identityMapPath.FullName `
    -Container $containerName `
    -Blob "IdentityMapLog.csv" `
    -Context $storageContext `
    -Force | Out-Null
Write-Host "  IdentityMapLog.csv uploaded." -ForegroundColor Green

# List container contents
Write-Host ""
Write-Host "  Container contents:" -ForegroundColor Gray
Get-AzStorageBlob -Container $containerName -Context $storageContext | ForEach-Object {
    $sizeMB = [math]::Round($_.Length / 1MB, 2)
    Write-Host "    $($_.Name) ($sizeMB MB)" -ForegroundColor DarkGray
}

# ── Generate SAS Token ──────────────────────────────────────────────────────
Write-Host ""
Write-Host "6. Generating SAS token..." -ForegroundColor Yellow

$sasExpiry = (Get-Date).AddDays(7)
$sasToken = New-AzStorageContainerSASToken `
    -Name $containerName `
    -Context $storageContext `
    -Permission rl `
    -ExpiryTime $sasExpiry

Write-Host "  SAS token generated." -ForegroundColor Green
Write-Host "  Expiry: $($sasExpiry.ToString('yyyy-MM-dd HH:mm:ss')) UTC" -ForegroundColor Gray
Write-Host "  Permissions: Read, List" -ForegroundColor Gray

# Save SAS token to file for reference
$sasFilePath = Join-Path $exportDir "sas-token.txt"
$sasToken | Out-File -FilePath $sasFilePath -Encoding UTF8
Write-Host "  SAS token saved to: $sasFilePath" -ForegroundColor DarkGray
Write-Host "  SECURITY: Treat this as a secret. Delete after migration." -ForegroundColor Yellow

# ── Update migration.json ──────────────────────────────────────────────────
Write-Host ""
Write-Host "7. Updating migration.json..." -ForegroundColor Yellow

$migrationJsonPath = $config.migration.migrationJsonPath
if (-not [string]::IsNullOrWhiteSpace($migrationJsonPath) -and (Test-Path $migrationJsonPath)) {
    $migrationSpec = Get-Content $migrationJsonPath -Raw | ConvertFrom-Json

    # Build the full SAS URL for the container
    $storageUrl = "https://$storageAccountName.blob.core.windows.net/$containerName"
    $safeSasToken = if ($sasToken.StartsWith("?")) { $sasToken } else { "?$sasToken" }
    $sasUrl = "$storageUrl$safeSasToken"
    $migrationSpec.Source.Location = $sasUrl

    $migrationSpec | ConvertTo-Json -Depth 10 | Set-Content $migrationJsonPath -Encoding UTF8
    Write-Host "  Updated: $migrationJsonPath" -ForegroundColor Green
    Write-Host "  - SAS token set" -ForegroundColor DarkGray
    Write-Host "  - DACPAC filename set to: $($config.dacpac.fileName)" -ForegroundColor DarkGray
} else {
    Write-Host "  WARNING: migration.json path not set or file not found." -ForegroundColor Yellow
    Write-Host "  You must manually update migration.json with:" -ForegroundColor Yellow
    Write-Host "    SAS Token:     $sasToken" -ForegroundColor Gray
    Write-Host "    DACPAC File:   $($config.dacpac.fileName)" -ForegroundColor Gray
}

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Azure Storage Setup Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Storage Account: $storageAccountName" -ForegroundColor Gray
Write-Host "  Container:       $containerName" -ForegroundColor Gray
Write-Host "  SAS Expiry:      $($sasExpiry.ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor Gray
Write-Host ""
Write-Host "  Remaining manual steps:" -ForegroundColor Yellow
Write-Host "    1. Verify organization name in migration.json" -ForegroundColor Gray
Write-Host "    2. Set ImportType to 'DryRun' or 'ProductionRun' in migration.json" -ForegroundColor Gray
Write-Host "    3. Run 07-run-import.ps1" -ForegroundColor Gray
