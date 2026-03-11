#Requires -Version 5.1
<#
.SYNOPSIS
    Validates prerequisites and collects environment information for Azure DevOps migration.
.DESCRIPTION
    Reads migration-config.json, validates connectivity to SQL Server, Azure DevOps Server,
    checks tool availability, and reports readiness.
.NOTES
    Run this script FIRST before any other migration script.
#>

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "migration-config.json")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Load Configuration ──────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found at: $ConfigPath`nCopy migration-config.json and fill in your values."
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

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Azure DevOps Migration - Prerequisites Check" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$passed = 0
$failed = 0
$warnings = 0

function Write-Check {
    param([string]$Name, [string]$Status, [string]$Detail)
    switch ($Status) {
        "PASS" { Write-Host "  [PASS] " -ForegroundColor Green -NoNewline; $script:passed++ }
        "FAIL" { Write-Host "  [FAIL] " -ForegroundColor Red -NoNewline; $script:failed++ }
        "WARN" { Write-Host "  [WARN] " -ForegroundColor Yellow -NoNewline; $script:warnings++ }
        "INFO" { Write-Host "  [INFO] " -ForegroundColor Gray -NoNewline }
    }
    Write-Host "$Name" -NoNewline
    if ($Detail) { Write-Host " - $Detail" -ForegroundColor Gray } else { Write-Host "" }
}

# ── 1. Configuration File Values ────────────────────────────────────────────
Write-Host "1. Configuration Values" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

$requiredValues = @(
    @{ Path = "environment.azureDevOpsServerUrl"; Value = $config.environment.azureDevOpsServerUrl },
    @{ Path = "environment.collectionName"; Value = $config.environment.collectionName },
    @{ Path = "environment.sqlServerInstance"; Value = $config.environment.sqlServerInstance },
    @{ Path = "environment.collectionDatabaseName"; Value = $config.environment.collectionDatabaseName },
    @{ Path = "azure.entraIdTenantDomain"; Value = $config.azure.entraIdTenantDomain },
    @{ Path = "azure.targetRegion"; Value = $config.azure.targetRegion },
    @{ Path = "tool.migratorPath"; Value = $config.tool.migratorPath }
)

foreach ($rv in $requiredValues) {
    if ([string]::IsNullOrWhiteSpace($rv.Value) -or $rv.Value -match "yourcompany|yourtenant") {
        Write-Check $rv.Path "FAIL" "Not configured (current: '$($rv.Value)')"
    } else {
        Write-Check $rv.Path "PASS" $rv.Value
    }
}

# ── Helper: Build SQL Connection String ───────────────────────────────────────
function Get-SqlConnectionString {
    param([string]$Database, [int]$Timeout = 10)
    $server = $config.environment.sqlServerInstance
    $base = "Data Source=$server;Initial Catalog=$Database;TrustServerCertificate=True;Connect Timeout=$Timeout"
    if ($config.sqlAuth -and $config.sqlAuth.mode -eq 'SqlAuthentication') {
        return "$base;User Id=$($config.sqlAuth.username);Password=$($config.sqlAuth.password)"
    } else {
        return "$base;Integrated Security=True"
    }
}

# ── 2. SQL Server Connectivity ──────────────────────────────────────────────
Write-Host ""
Write-Host "2. SQL Server Connectivity" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

try {
    $sqlConn = New-Object System.Data.SqlClient.SqlConnection
    $sqlConn.ConnectionString = Get-SqlConnectionString -Database $config.environment.configurationDatabaseName
    $sqlConn.Open()
    Write-Check "Configuration database" "PASS" "$($config.environment.configurationDatabaseName) on $($config.environment.sqlServerInstance)"
    $sqlConn.Close()
} catch {
    Write-Check "Configuration database" "FAIL" $_.Exception.Message
}

try {
    $sqlConn = New-Object System.Data.SqlClient.SqlConnection
    $sqlConn.ConnectionString = Get-SqlConnectionString -Database $config.environment.collectionDatabaseName
    $sqlConn.Open()
    Write-Check "Collection database" "PASS" "$($config.environment.collectionDatabaseName) on $($config.environment.sqlServerInstance)"

    # Check TFSEXECROLE
    $cmd = $sqlConn.CreateCommand()
    $cmd.CommandText = "SELECT IS_MEMBER('TFSEXECROLE')"
    $result = $cmd.ExecuteScalar()
    if ($result -eq 1) {
        Write-Check "TFSEXECROLE membership" "PASS" "Current user has TFSEXECROLE"
    } else {
        Write-Check "TFSEXECROLE membership" "FAIL" "Current user does NOT have TFSEXECROLE on $($config.environment.collectionDatabaseName)"
    }

    # Get database size
    $cmd2 = $sqlConn.CreateCommand()
    $cmd2.CommandText = @"
SELECT
    CAST(SUM(size) * 8.0 / 1024 / 1024 AS DECIMAL(10,2)) AS SizeGB
FROM sys.database_files
"@
    $sizeGB = $cmd2.ExecuteScalar()
    Write-Check "Collection database size" "INFO" "$sizeGB GB"
    if ([decimal]$sizeGB -gt 150) {
        Write-Check "DACPAC method" "WARN" "Database > 150 GB. You must use the SQL Azure VM method."
    } else {
        Write-Check "DACPAC method" "PASS" "Database ≤ 150 GB. DACPAC method is supported."
    }

    # Get top 5 largest tables
    $cmd3 = $sqlConn.CreateCommand()
    $cmd3.CommandText = @"
SELECT TOP 5
    SCHEMA_NAME(t.schema_id) + '.' + t.name AS TableName,
    CAST(SUM(a.total_pages) * 8.0 / 1024 AS DECIMAL(10,2)) AS SizeMB
FROM sys.tables t
INNER JOIN sys.indexes i ON t.object_id = i.object_id
INNER JOIN sys.partitions p ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN sys.allocation_units a ON p.partition_id = a.container_id
GROUP BY t.schema_id, t.name
ORDER BY SUM(a.total_pages) DESC
"@
    $reader = $cmd3.ExecuteReader()
    Write-Host "   Top 5 largest tables:" -ForegroundColor DarkGray
    while ($reader.Read()) {
        Write-Host "     $($reader['TableName']): $($reader['SizeMB']) MB" -ForegroundColor DarkGray
    }
    $reader.Close()

    $sqlConn.Close()
} catch {
    Write-Check "Collection database" "FAIL" $_.Exception.Message
}

# ── 3. Azure DevOps Server Connectivity ─────────────────────────────────────
Write-Host ""
Write-Host "3. Azure DevOps Server Connectivity" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

$collectionUrl = "$($config.environment.azureDevOpsServerUrl)/$($config.environment.collectionName)"
try {
    $response = Invoke-WebRequest -Uri "$collectionUrl/_apis/projects?api-version=5.0" -UseDefaultCredentials -TimeoutSec 10 -UseBasicParsing
    if ($response.StatusCode -eq 200) {
        Write-Check "Azure DevOps Server API" "PASS" $collectionUrl
    }
} catch {
    Write-Check "Azure DevOps Server API" "FAIL" "Cannot reach $collectionUrl - $($_.Exception.Message)"
}

# Get project count
try {
    $projResponse = Invoke-RestMethod -Uri "$collectionUrl/_apis/projects?`$top=1000&api-version=5.0" -UseDefaultCredentials -TimeoutSec 10
    $projectCount = $projResponse.count
    Write-Check "Project count" "INFO" "$projectCount projects in collection"
    if ($projectCount -gt 1000) {
        Write-Check "Project limit" "FAIL" "Azure DevOps Services limit is 1000 projects. You have $projectCount."
    } elseif ($projectCount -gt 300) {
        Write-Check "Project limit" "WARN" "Microsoft recommends 300 or fewer projects. You have $projectCount."
    } else {
        Write-Check "Project limit" "PASS" "$projectCount projects (within recommended 300)"
    }
} catch {
    Write-Check "Project count" "WARN" "Could not query projects: $($_.Exception.Message)"
}

# ── 4. Data Migration Tool ──────────────────────────────────────────────────
Write-Host ""
Write-Host "4. Data Migration Tool" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

if (Test-Path $config.tool.migratorPath) {
    Write-Check "Migrator.exe" "PASS" $config.tool.migratorPath
    try {
        $null = & $config.tool.migratorPath help 2>&1
        Write-Check "Migrator.exe runs" "PASS" "Tool executes successfully"
    } catch {
        Write-Check "Migrator.exe runs" "WARN" "Tool found but could not execute: $($_.Exception.Message)"
    }
} else {
    Write-Check "Migrator.exe" "FAIL" "Not found at: $($config.tool.migratorPath)"
}

# ── 5. SqlPackage.exe ───────────────────────────────────────────────────────
Write-Host ""
Write-Host "5. SqlPackage.exe" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

if (Test-Path $config.tool.sqlPackagePath) {
    Write-Check "SqlPackage.exe" "PASS" $config.tool.sqlPackagePath
} else {
    # Try common locations
    $commonPaths = @(
        "C:\Program Files\Microsoft SQL Server\160\DAC\bin\SqlPackage.exe",
        "C:\Program Files\Microsoft SQL Server\150\DAC\bin\SqlPackage.exe",
        "C:\Program Files (x86)\Microsoft SQL Server\160\DAC\bin\SqlPackage.exe",
        "C:\Program Files (x86)\Microsoft SQL Server\150\DAC\bin\SqlPackage.exe"
    )
    $found = $commonPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($found) {
        Write-Check "SqlPackage.exe" "WARN" "Not at configured path, but found at: $found. Update config."
    } else {
        Write-Check "SqlPackage.exe" "FAIL" "Not found. Download MSI from https://learn.microsoft.com/sql/tools/sqlpackage/release-notes-sqlpackage"
    }
}

# ── 6. Azure Region Validation ──────────────────────────────────────────────
Write-Host ""
Write-Host "6. Azure Region" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

$supportedRegions = @("CUS", "WEU", "AUE", "SBR", "IND", "CCA", "SEA")
if ($config.azure.targetRegion -in $supportedRegions) {
    Write-Check "Target region" "PASS" "$($config.azure.targetRegion) is supported"
} else {
    Write-Check "Target region" "FAIL" "'$($config.azure.targetRegion)' is not supported. Must be one of: $($supportedRegions -join ', ')"
}

# ── 7. Export Directory ─────────────────────────────────────────────────────
Write-Host ""
Write-Host "7. Export Directory" -ForegroundColor Yellow
Write-Host "   ---" -ForegroundColor DarkGray

$exportPath = $config.export.outputPath
if (-not (Test-Path $exportPath)) {
    try {
        New-Item -Path $exportPath -ItemType Directory -Force | Out-Null
        Write-Check "Export directory" "PASS" "Created: $exportPath"
    } catch {
        Write-Check "Export directory" "FAIL" "Cannot create: $exportPath - $($_.Exception.Message)"
    }
} else {
    Write-Check "Export directory" "PASS" "Exists: $exportPath"
}

# ── 8. DACPAC Output Directory ──────────────────────────────────────────────
$dacpacPath = $config.dacpac.outputPath
if (-not (Test-Path $dacpacPath)) {
    try {
        New-Item -Path $dacpacPath -ItemType Directory -Force | Out-Null
        Write-Check "DACPAC output directory" "PASS" "Created: $dacpacPath"
    } catch {
        Write-Check "DACPAC output directory" "FAIL" "Cannot create: $dacpacPath - $($_.Exception.Message)"
    }
} else {
    Write-Check "DACPAC output directory" "PASS" "Exists: $dacpacPath"
}

# Check available disk space for DACPAC
$dacpacDrive = (Split-Path $dacpacPath -Qualifier)
$driveInfo = Get-PSDrive ($dacpacDrive.TrimEnd(':'))
$freeGB = [math]::Round($driveInfo.Free / 1GB, 2)
Write-Check "Free disk space ($dacpacDrive)" "INFO" "$freeGB GB available"

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Summary: $passed passed, $failed failed, $warnings warnings" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

if ($failed -gt 0) {
    Write-Host ""
    Write-Host "  Fix all FAIL items before proceeding with migration." -ForegroundColor Red
    Write-Host "  Update migration-config.json and re-run this script." -ForegroundColor Red
    exit 1
} elseif ($warnings -gt 0) {
    Write-Host ""
    Write-Host "  Review WARN items. They may not block migration but could cause issues." -ForegroundColor Yellow
    exit 0
} else {
    Write-Host ""
    Write-Host "  All checks passed. You can proceed to the next script." -ForegroundColor Green
    exit 0
}
