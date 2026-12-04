<# Run after the TS restart in installed Windows. No flash is executed here. #>
[CmdletBinding()]
param([string]$ExpectedVersion, [string[]]$ExpectedPlatformIds, [switch]$ResumeBitLocker)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.DellBIOS.psm1') -ErrorAction Stop
$ts = $null
try { $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment -ErrorAction Stop } catch { }
try {
    if ($null -ne $ts) {
        if (-not $ExpectedVersion) { $ExpectedVersion=$ts.Value('DATBIOSTargetVersion') }
        if (-not $ExpectedPlatformIds) { $ExpectedPlatformIds=@($ts.Value('OSDBIOSPlatformIds') -split '[,;\s]+' | Where-Object { $_ }) }
        if ($ts.Value('DATBIOSSuspendedByUs') -match '^(?i:true|1)$') { $ResumeBitLocker=$true }
    }
    if (-not $ExpectedVersion -or -not $ExpectedPlatformIds) { throw 'Expected Dell BIOS version and system IDs are required.' }
    $hardware = Confirm-OSDDellBIOSApplied -ExpectedVersion $ExpectedVersion -ExpectedPlatformIds $ExpectedPlatformIds -ResumeBitLocker:$ResumeBitLocker
    Write-Host "Dell BIOS verified: $($hardware.BIOSVersion); BitLocker completion checked if we suspended it."
    if ($null -ne $ts) { $ts.Value('DATBIOSVerified')='True'; $ts.Value('DATBIOSResult')='Verified'; $ts.Value('DATBIOSRestartRequired')='False' }
    exit 0
} catch {
    if ($null -ne $ts) { $ts.Value('DATBIOSVerified')='False'; $ts.Value('DATBIOSResult')='VerificationFailed' }
    Write-Host "Dell BIOS verification failed: $($_.Exception.Message)"
    exit 1
}
