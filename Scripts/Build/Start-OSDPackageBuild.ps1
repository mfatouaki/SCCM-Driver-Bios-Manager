<#
.SYNOPSIS
    Discover, compare, publish and verify configured OEM packages.
.DESCRIPTION
    HP and Dell are implemented providers. No DAT catalogs, no online module
    installation, and no device deployment. New versions use immutable source
    folders. Equal/older versions reconcile existing package distribution.
    -WhatIf reads HP/SCCM metadata and writes local logs/cache only.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ConfigPath,
    [ValidateSet('Drivers', 'BIOS', 'All')][string]$PackageType,
    [string]$HPCMSLModuleRoot,
    [switch]$KeepStaging
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (($PSVersionTable.PSVersion.Major -lt 5) -or
    (($PSVersionTable.PSVersion.Major -eq 5) -and ($PSVersionTable.PSVersion.Minor -lt 1))) {
    throw "Windows PowerShell 5.1 (64 bits) is required. Detected version: $($PSVersionTable.PSVersion)."
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    # $PSScriptRoot is not reliably populated while parameter defaults are evaluated in Windows PowerShell 5.1.
    $ConfigPath = Join-Path $root 'Config\BuildConfig.json'
}
Import-Module (Join-Path $root 'Modules\Common\OSDAutomation.Common.psm1') -ErrorAction Stop
Import-Module (Join-Path $root 'Modules\ConfigMgr\OSDAutomation.ConfigMgr.psm1') -ErrorAction Stop
Import-Module (Join-Path $root 'Modules\Providers\HP\OSDAutomation.HP.psm1') -ErrorAction Stop
Import-Module (Join-Path $root 'Modules\Providers\Dell\OSDAutomation.Dell.psm1') -ErrorAction Stop

$log = $null; $context = $null; $localLock = $null; $sourceLock = $null; $runRoot = $null
$stagingCreated = $false
$failed = $false; $fatalError = $null; $results = @(); $started = Get-Date
try {
    Write-Host 'Loading build configuration...'
    $config = Get-OSDConfiguration $ConfigPath $root
    $log = New-OSDLogSession $config.LogPath
    Write-OSDLog $log "Build started. Configuration: $($config.ConfigPath). Log: $($log.Path)."
    if ($config.PackageRetention.Enabled) { Write-OSDLog $log "Retention enabled: keeping the latest plus $($config.PackageRetention.RetainCount) previous version(s); delete sources=$($config.PackageRetention.DeleteSourceFolderOnRemoval). Run outside active OSD task sequences: dynamically downloaded packages are not explicit TS references." Warning }
    if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell 5.1 for the build.' }
    if (-not $WhatIfPreference) { Assert-OSDBuildElevation }
    if ($HPCMSLModuleRoot) { $config.Providers.HP.ModuleRoot = Resolve-OSDPath $HPCMSLModuleRoot $root }
    if ($PSBoundParameters.ContainsKey('PackageType')) { $config.PackageType = $PackageType }
    $lockPath = Join-Path $config.LogPath 'PackageBuild.lock'
    try { $localLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { throw "Cannot acquire the local build lock. Another job may be running: $($_.Exception.Message)" }
    if (-not $WhatIfPreference) {
        try { Remove-OSDExpiredBuildLogs -Directory $config.LogPath -RetentionDays $config.LogRetentionDays -LogSession $log -Confirm:$false }
        catch { Write-OSDLog $log "Log cleanup could not finish: $($_.Exception.Message)" Warning }
    }
    # Keep the full RunId in logs, not in deep OEM extraction paths.
    $stagingParent = Join-Path $config.TempPath 'PB'
    do { $runRoot = Join-Path $stagingParent ([guid]::NewGuid().ToString('N').Substring(0, 8)) }
    while (Test-Path -LiteralPath $runRoot)
    if (-not (Test-OSDChildPath $runRoot $stagingParent) -or (Test-Path -LiteralPath $runRoot)) { throw 'Unsafe or already-existing staging directory.' }
    New-Item -Path $runRoot -ItemType Directory -WhatIf:$false -ErrorAction Stop | Out-Null
    $stagingCreated = $true
    Assert-OSDNoReparsePoint $runRoot
    Write-OSDLog $log "Staging for run $($log.RunId): $runRoot."
    if ($WhatIfPreference) { Write-OSDLog $log 'Discovery only: local logs and catalog cache; no SoftPaq downloads, no package source or SCCM writes.' }
    else {
        # Shared by publishers on different servers and by the Drivers/BIOS jobs.
        Write-OSDLog $log 'Acquiring the package-source publication lock.'
        if (-not (Test-Path -LiteralPath $config.PackagePath -PathType Container)) { throw 'Configured UNC PackagePath must already exist and be accessible.' }
        Assert-OSDNoReparsePoint $config.PackagePath
        try { $sourceLock = [IO.File]::Open((Join-Path $config.PackagePath '.OSDAutomation.Build.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch { throw "Cannot acquire the source-share lock; another server may be publishing, or write access is missing. $($_.Exception.Message)" }
        Test-OSDPublicationLongPathIO $config.PackagePath $log
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-OSDLog $log "Connecting to the SMS Provider via CIM/DCOM, operation limit $($config.ConfigMgr.OperationTimeoutSeconds)s."
    $context = New-OSDConfigMgrContext $config $log
    Resolve-OSDDistributionTargets $context | Out-Null
    $catalog = $null
    if ($config.PackageType -in @('Drivers', 'All') -and @($config.Models | Where-Object OEM -eq HP).Count -gt 0) { $catalog = Get-OSDHPDriverCatalog $config $runRoot $log }
    $dellCatalogs = $null
    if (@($config.Models | Where-Object OEM -eq Dell).Count -gt 0) {
        $dellCatalogs = Get-OSDDellCatalogs $config $runRoot $log
        if ($config.PackageType -in @('Drivers','All')) { Write-OSDLog $log 'Dell packs target the Windows family/architecture published by Dell; the catalog does not provide HP-style per-feature-release recommendations.' }
    }
    $units = @()
    foreach ($model in $config.Models) {
        if ($config.PackageType -in @('Drivers', 'All')) {
            foreach ($os in $config.OS) { $units += [pscustomobject]@{ Model = $model; OS = $os; Type = 'Drivers' } }
        }
        # Firmware is OS-independent; one explicit OS is used only for discovery.
        if ($config.PackageType -in @('BIOS', 'All')) { $units += [pscustomobject]@{ Model = $model; OS = $config.OS[0]; Type = 'BIOS' } }
    }
    $unitIndex = 0
    foreach ($unit in $units) {
        $unitIndex++
        $identity = Get-OSDPackageIdentity $context $unit.Model $unit.OS $unit.Type
        $result = [ordered]@{ Name = $identity.Name; Type = $unit.Type; Version = $null; PackageID = $null; Status = 'Failed'; Retention = @(); Error = $null }
        try {
            Write-OSDLog $log "Discovering: $($identity.Name)."
            $candidate = switch ($unit.Model.OEM) {
                'HP' {
                    if ($unit.Type -eq 'Drivers') { Select-OSDHPDriverPackage $catalog $unit.Model $unit.OS $config }
                    else { Get-OSDHPBIOSPackage $config $unit.Model $unit.OS $runRoot $log }
                }
                'Dell' {
                    if ($unit.Type -eq 'Drivers') { Select-OSDDellDriverPackage $dellCatalogs.Drivers $unit.Model $unit.OS $config }
                    else { Get-OSDDellBIOSPackage $dellCatalogs.BIOSIndex $config $unit.Model $runRoot $log }
                }
                default { throw "Provider '$($unit.Model.OEM)' is not implemented. No network fallback is permitted." }
            }
            $result.Version = $candidate.Version
            $decision = Get-OSDPackageUpdateDecision $context $identity $candidate.Version
            if ($decision.Create) {
                Write-OSDLog $log "Newer/new package: $($candidate.Version), $($candidate.SoftPaqId)."
                if ($PSCmdlet.ShouldProcess($identity.Name, "Download, publish and distribute $($candidate.Version)")) {
                    $unitRoot = Join-Path $runRoot ($unitIndex.ToString('D2'))
                    if (Test-Path -LiteralPath $unitRoot) { throw 'Package staging directory already exists.' }
                    $content = if ($unit.Model.OEM -eq 'Dell') { Expand-OSDDellPackage $config $candidate $unitRoot $log } else { Expand-OSDHPSoftPaq $config $candidate $unitRoot $log }
                    New-OSDContentManifest $identity $candidate $content -LogSession $log | Out-Null
                    $package = Publish-OSDConfigMgrPackage $context $identity $candidate $content -Confirm:$false
                    $result.PackageID = $package.PackageID
                    if (-not (Sync-OSDConfigMgrDistribution $context $identity $package.PackageID -Confirm:$false)) { throw 'Distribution was not confirmed.' }
                    $result.Status = if ($config.PackageRetention.Enabled) { 'CreatedAndDistributed' } else { 'CreatedDistributionNotVerified' }
                } else { $result.Status = if ($WhatIfPreference) { 'WouldCreate' } else { 'Declined' } }
            } else {
                $package = $decision.Existing
                $result.Version = $package.Version; $result.PackageID = $package.PackageID
                Write-OSDLog $log "Keeping $($package.PackageID), version $($package.Version): equal or newer than the $($unit.Model.OEM) candidate; checking distribution."
                if (-not $WhatIfPreference -and $PSCmdlet.ShouldProcess($package.PackageID, 'Reconcile configured console folder and distribution')) {
                    $folder = Resolve-OSDConsoleFolder $context $identity -Confirm:$false
                    Set-OSDPackageConsoleFolder $context $identity $package.PackageID $folder -Confirm:$false
                    if (-not (Sync-OSDConfigMgrDistribution $context $identity $package.PackageID -Confirm:$false)) { throw 'Distribution was not confirmed.' }
                    $result.Status = if ($config.PackageRetention.Enabled) { 'ExistingAndDistributed' } else { 'ExistingDistributionNotVerified' }
                } elseif ($WhatIfPreference) {
                    $complete = Sync-OSDConfigMgrDistribution $context $identity $package.PackageID -WhatIf
                    $result.Status = if ($complete) { 'AlreadyDistributed' } else { 'WouldReconcileDistribution' }
                } else { $result.Status = 'Declined' }
            }
            if ($config.PackageRetention.Enabled -and $result.Status -in @('CreatedAndDistributed', 'ExistingAndDistributed', 'AlreadyDistributed')) {
                # Includes retries after a previous creation/distribution succeeded.
                # No retention is run if publication/distribution failed or was declined.
                $result.Retention = @(Invoke-OSDPackageRetention $context $identity $result.PackageID -WhatIf:$WhatIfPreference -Confirm:$false)
                if (@($result.Retention | Where-Object { $_.Action -in @('Failed', 'SourceCleanupFailed') }).Count -gt 0) { throw 'Package retention was incomplete. See the Retention entries in the build summary.' }
            }
        } catch {
            $failed = $true; $result.Error = $_.Exception.Message
            Write-OSDLog $log "$($identity.Name): $($result.Error)" Error
        }
        $results += [pscustomobject]$result
    }
} catch {
    $failed = $true; $fatalError = $_.Exception.Message
    if ($null -ne $log) { Write-OSDLog $log $_.Exception.Message Error } else { Write-Host "BUILD FAILED: $($_.Exception.Message)" }
} finally {
    # One cleanup failure must not prevent the other locks being released or
    # erase the original failure before the JSON summary can be written.
    foreach ($cleanup in @(
        { if ($null -ne $context) { Close-OSDConfigMgrContext $context } },
        { if ($null -ne $sourceLock) { $sourceLock.Dispose() } },
        { if ($null -ne $localLock) { $localLock.Dispose() } }
    )) {
        try { & $cleanup }
        catch {
            $failed = $true
            $cleanupError = "Build resource cleanup failed: $($_.Exception.Message)"
            $fatalError = if ($fatalError) { "$fatalError; $cleanupError" } else { $cleanupError }
            Write-Warning $cleanupError
        }
    }
    if ($stagingCreated -and $runRoot -and (Test-Path -LiteralPath $runRoot)) {
        if (-not $KeepStaging -and -not $failed) {
            try {
                if (-not (Test-OSDChildPath $runRoot $stagingParent)) { throw 'Unsafe staging cleanup path.' }
                Assert-OSDNoReparsePoint $runRoot -Recurse
                Remove-Item -LiteralPath $runRoot -Recurse -Force -WhatIf:$false -ErrorAction Stop
            } catch { $failed = $true; $fatalError = "Staging cleanup failed: $($_.Exception.Message)"; if ($null -ne $log) { Write-OSDLog $log $fatalError Error } }
        } elseif ($null -ne $log) { Write-OSDLog $log "Staging retained for inspection: $runRoot" Warning }
    }
    if ($null -ne $log) {
        $summary = [ordered]@{ RunId = $log.RunId; Started = $started.ToString('o'); Finished = (Get-Date).ToString('o'); DiscoveryOnly = [bool]$WhatIfPreference; Success = -not $failed; Error = $fatalError; Results = $results; Staging = $runRoot }
        ConvertTo-Json -InputObject $summary -Depth 8 | Set-Content -LiteralPath $log.SummaryPath -Encoding UTF8 -WhatIf:$false -ErrorAction Stop
        Write-OSDLog $log "Build completed. Success=$(-not $failed). Summary: $($log.SummaryPath)."
    }
}
if ($failed) { exit 1 }
exit 0
