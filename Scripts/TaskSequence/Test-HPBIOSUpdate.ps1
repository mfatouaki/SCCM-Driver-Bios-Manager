<# Run AFTER the TS restart. Verify actual BIOS application, then resume protection
   if our BIOS step suspended it. Never rely solely on an automatic reboot count. #>
[CmdletBinding()]
param([string]$ExpectedVersion, [string[]]$ExpectedPlatformIds, [switch]$RequireBitLocker, [switch]$ResumeBitLocker)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.Client.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.HPBIOS.psm1') -ErrorAction Stop
$ts = $null
try { $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment -ErrorAction Stop } catch { }
$logDirectory = if ($null -ne $ts) { $ts.Value('_SMSTSLogPath') } else { Join-Path $env:WINDIR 'Temp' }
New-Item -Path $logDirectory -ItemType Directory -Force -ErrorAction Stop | Out-Null
$logFile = Join-Path $logDirectory 'Test-HPBIOSUpdate.log'
$verificationLogger = {
    param([string]$Message, [int]$Severity = 1)
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="Test-HPBIOSUpdate" context="" type="{3}" thread="{4}" file="">' -f $Message, (Get-Date -Format 'HH:mm:ss.fff'), (Get-Date -Format 'MM-dd-yyyy'), $Severity, $PID
    Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -ErrorAction Stop
    Write-Host $Message
}.GetNewClosure()
try {
    & $verificationLogger 'Starting post-restart BIOS verification and BitLocker completion.' 1
    if (-not $ExpectedVersion -and $null -ne $ts) { $ExpectedVersion = $ts.Value('DATBIOSTargetVersion') }
    if (-not $ExpectedVersion) { throw 'Expected BIOS version is required for post-restart verification.' }
    if ($null -ne $ts) {
        if (-not $ExpectedPlatformIds) { $ExpectedPlatformIds = @($ts.Value('OSDBIOSPlatformIds') -split '[,;\s]+' | Where-Object { $_ }) }
        if ($ts.Value('DATBIOSSuspendedByUs') -match '^(?i:true|1)$') { $RequireBitLocker = $true; $ResumeBitLocker = $true }
    }
    $hardware = Confirm-OSDHPBIOSApplied -ExpectedVersion $ExpectedVersion -ExpectedPlatformIds $ExpectedPlatformIds -RequireBitLocker:$RequireBitLocker -ResumeBitLocker:$ResumeBitLocker -Logger $verificationLogger
    & $verificationLogger "HP BIOS verified after restart: $($hardware.BIOSVersion)." 1
    if ($RequireBitLocker -or $ResumeBitLocker) { & $verificationLogger 'BitLocker protection verified active after BIOS completion.' 1 }
    if ($null -ne $ts) { $ts.Value('DATBIOSVerified') = 'True'; $ts.Value('DATBIOSResult') = 'Verified'; $ts.Value('DATBIOSRestartRequired') = 'False' }
    exit 0
} catch {
    if ($null -ne $ts) { $ts.Value('DATBIOSVerified') = 'False'; $ts.Value('DATBIOSResult') = 'VerificationFailed' }
    & $verificationLogger $_.Exception.Message 3
    exit 1
}
