#Requires -Version 5.1
<#
.SYNOPSIS
    Detaches the collection and generates a DACPAC file using SqlPackage.exe.
.DESCRIPTION
    - Optionally detaches the Team Project Collection (requires confirmation)
    - Generates a DACPAC from the collection database using SqlPackage.exe
    - Validates the DACPAC was created successfully
.NOTES
    Corresponds to execution/phase-3-prepare-infra.md (Steps 1-2, Method A)
    WARNING: Detaching takes the collection OFFLINE for all users.
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json"),
    [switch]$DetachCollection,
    [switch]$SkipDetach
)

$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath"
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

# Resolve relative tool paths from project root (one level up from scripts/)
$projectRoot = Split-Path $PSScriptRoot -Parent
foreach ($prop in @('migratorPath','sqlPackagePath','tfsConfigPath')) {
    $val = $config.tool.$prop
    if ($val -and -not [System.IO.Path]::IsPathRooted($val)) {
        $config.tool.$prop = Join-Path $projectRoot $val
    }
}

$sqlInstance = $config.environment.sqlServerInstance
$collectionDb = $config.environment.collectionDatabaseName
$collectionName = $config.environment.collectionName
$sqlPackagePath = $config.tool.sqlPackagePath
$dacpacOutputDir = $config.dacpac.outputPath
$dacpacFileName = $config.dacpac.fileName
$dacpacFullPath = Join-Path $dacpacOutputDir $dacpacFileName

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Phase 3a: Detach Collection & Generate DACPAC" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  SQL Instance:    $sqlInstance" -ForegroundColor Gray
Write-Host "  Collection DB:   $collectionDb" -ForegroundColor Gray
Write-Host "  SqlPackage.exe:  $sqlPackagePath" -ForegroundColor Gray
Write-Host "  DACPAC output:   $dacpacFullPath" -ForegroundColor Gray
Write-Host ""

# ── Validate SqlPackage.exe ─────────────────────────────────────────────────
if (-not (Test-Path $sqlPackagePath)) {
    Write-Error @"
SqlPackage.exe not found at: $sqlPackagePath

Download the .NET Framework version (MSI Installer) from:
  https://learn.microsoft.com/sql/tools/sqlpackage/release-notes-sqlpackage

IMPORTANT: Do NOT use the dotnet CLI or .zip (.NET 6) versions.
"@
}

# ── Ensure DACPAC output directory exists ───────────────────────────────────
if (-not (Test-Path $dacpacOutputDir)) {
    New-Item -Path $dacpacOutputDir -ItemType Directory -Force | Out-Null
    Write-Host "  Created output directory: $dacpacOutputDir" -ForegroundColor Gray
}

# ── Check disk space ────────────────────────────────────────────────────────
Write-Host "Checking disk space..." -ForegroundColor Yellow

# Check DACPAC output drive
$dacpacDrive = Split-Path $dacpacOutputDir -Qualifier
$driveInfo = Get-PSDrive ($dacpacDrive.TrimEnd(':'))
$freeGB = [math]::Round($driveInfo.Free / 1GB, 2)
Write-Host "  $dacpacDrive free space: $freeGB GB" -ForegroundColor Gray

# Check temp drive
$tempDrive = Split-Path $env:TEMP -Qualifier
$tempDriveInfo = Get-PSDrive ($tempDrive.TrimEnd(':'))
$tempFreeGB = [math]::Round($tempDriveInfo.Free / 1GB, 2)
Write-Host "  $tempDrive (TEMP) free space: $tempFreeGB GB" -ForegroundColor Gray

# Get collection DB size for reference
try {
    $sqlConnBase = "Data Source=$sqlInstance;Initial Catalog=$collectionDb;TrustServerCertificate=True;Connect Timeout=10"
    if ($config.sqlAuth -and $config.sqlAuth.mode -eq 'SqlAuthentication') {
        $sqlConnBase += ";User Id=$($config.sqlAuth.username);Password=$($config.sqlAuth.password)"
    } else {
        $sqlConnBase += ";Integrated Security=True"
    }
    $sqlConn = New-Object System.Data.SqlClient.SqlConnection($sqlConnBase)
    $sqlConn.Open()
    $sizeCmd = $sqlConn.CreateCommand()
    $sizeCmd.CommandText = "SELECT CAST(SUM(size) * 8.0 / 1024 / 1024 AS DECIMAL(10,2)) FROM sys.database_files"
    $dbSizeGB = $sizeCmd.ExecuteScalar()
    Write-Host "  Collection DB size: $dbSizeGB GB" -ForegroundColor Gray

    if ([decimal]$dbSizeGB -gt 150) {
        Write-Host ""
        Write-Host "  WARNING: Database is larger than 150 GB ($dbSizeGB GB)." -ForegroundColor Red
        Write-Host "  You MUST use the SQL Azure VM method instead of DACPAC." -ForegroundColor Red
        Write-Host "  See: execution/phase-3-prepare-infra.md Method B" -ForegroundColor Red
        $sqlConn.Close()
        exit 1
    }

    # Get largest table size
    $tableCmd = $sqlConn.CreateCommand()
    $tableCmd.CommandText = @"
SELECT TOP 1
    CAST(SUM(a.total_pages) * 8.0 / 1024 / 1024 AS DECIMAL(10,2)) AS SizeGB
FROM sys.tables t
INNER JOIN sys.indexes i ON t.object_id = i.object_id
INNER JOIN sys.partitions p ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN sys.allocation_units a ON p.partition_id = a.container_id
GROUP BY t.name
ORDER BY SUM(a.total_pages) DESC
"@
    $largestTableGB = $tableCmd.ExecuteScalar()
    Write-Host "  Largest table: $largestTableGB GB (TEMP dir needs this much space)" -ForegroundColor Gray

    if ($tempFreeGB -lt [decimal]$largestTableGB) {
        Write-Host ""
        Write-Host "  WARNING: TEMP drive ($tempDrive) may not have enough space!" -ForegroundColor Yellow
        Write-Host "  Redirect with: `$env:TEMP = 'D:\temp' before running this script." -ForegroundColor Yellow
    }

    $sqlConn.Close()
} catch {
    Write-Host "  Warning: Could not query database size: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ── Step 1: Detach Collection ───────────────────────────────────────────────
if (-not $SkipDetach) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  DETACH COLLECTION" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  WARNING: This takes the collection OFFLINE." -ForegroundColor Red
    Write-Host "  All users will lose access until the collection is reattached." -ForegroundColor Red
    Write-Host ""

    if (-not $DetachCollection) {
        $detachConfirm = Read-Host "Detach collection '$collectionName'? Type 'DETACH' to confirm"
        if ($detachConfirm -ne "DETACH") {
            Write-Host "  Detach skipped. Use -SkipDetach if already detached." -ForegroundColor Yellow
            Write-Host "  NOTE: DACPAC generation requires a detached collection for consistent data." -ForegroundColor Yellow
        } else {
            $DetachCollection = $true
        }
    }

    if ($DetachCollection) {
        Write-Host "  Detaching collection '$collectionName'..." -ForegroundColor Yellow

        # Find TfsConfig.exe
        $tfsConfigPaths = @(
            "${env:ProgramFiles}\Azure DevOps Server 2022\Tools\TfsConfig.exe",
            "${env:ProgramFiles}\Azure DevOps Server 2020\Tools\TfsConfig.exe",
            "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TfsConfig.exe"
        )
        $tfsConfig = $tfsConfigPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

        if ($tfsConfig) {
            Write-Host "  Using TfsConfig: $tfsConfig" -ForegroundColor DarkGray
            & $tfsConfig collection /detach /collectionName:$collectionName
            if ($LASTEXITCODE -eq 0) {
                Write-Host "  Collection detached successfully." -ForegroundColor Green
            } else {
                Write-Host "  TfsConfig detach returned exit code: $LASTEXITCODE" -ForegroundColor Red
                Write-Host "  You may need to detach via the Admin Console instead." -ForegroundColor Yellow
            }
        } else {
            Write-Host "  TfsConfig.exe not found at common locations." -ForegroundColor Yellow
            Write-Host "  Please detach manually:" -ForegroundColor Yellow
            Write-Host "    Admin Console > Team Project Collections > $collectionName > Detach" -ForegroundColor Gray
            Write-Host ""
            $null = Read-Host "Press Enter after manually detaching the collection"
        }
    }
} else {
    Write-Host ""
    Write-Host "  Skipping detach (assumed already detached)." -ForegroundColor DarkGray
}

# ── Step 2: Generate DACPAC ─────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Generating DACPAC" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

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

Write-Host "  Command:" -ForegroundColor DarkGray
Write-Host "    `"$sqlPackagePath`" $($sqlPackageArgs -join ' ')" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  This may take a long time depending on database size..." -ForegroundColor Yellow
Write-Host ""

$startTime = Get-Date

& $sqlPackagePath @sqlPackageArgs

$exitCode = $LASTEXITCODE
$duration = (Get-Date) - $startTime

Write-Host ""
Write-Host "  Duration:  $($duration.ToString('hh\:mm\:ss'))" -ForegroundColor Gray
Write-Host "  Exit code: $exitCode" -ForegroundColor $(if ($exitCode -eq 0) { "Green" } else { "Red" })

# ── Verify DACPAC ───────────────────────────────────────────────────────────
if (Test-Path $dacpacFullPath) {
    $dacpacFile = Get-Item $dacpacFullPath
    $dacpacSizeGB = [math]::Round($dacpacFile.Length / 1GB, 2)
    Write-Host ""
    Write-Host "  DACPAC created successfully:" -ForegroundColor Green
    Write-Host "    Path: $dacpacFullPath" -ForegroundColor Gray
    Write-Host "    Size: $dacpacSizeGB GB ($([math]::Round($dacpacFile.Length / 1MB, 0)) MB)" -ForegroundColor Gray
} else {
    Write-Host ""
    Write-Host "  ERROR: DACPAC file was not created at: $dacpacFullPath" -ForegroundColor Red
    Write-Host "  Check SqlPackage.exe output for errors." -ForegroundColor Red
    exit 1
}

# ── Next Steps ──────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  DACPAC Generation Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Next: Run 06-upload-to-azure-storage.ps1" -ForegroundColor Yellow
Write-Host "  This will create Azure Storage and upload the DACPAC + identity map." -ForegroundColor Gray

exit $exitCode
