<#
.SYNOPSIS
    Apply a validated HP BIOS package in full Windows; the TS owns the restart.
.DESCRIPTION
    No downgrade and no automatic restart. -PasswordBin is optional when no BIOS
    setup password is configured. Deploy the two client modules and policy JSON
    beside this script. Follow a successful update with a conditional Restart
    Computer step and Test-HPBIOSUpdate.ps1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$PasswordBin,
    [string]$PolicyPath,
    [string]$ExpectedVersion,
    [string[]]$ExpectedPlatformIds
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($PolicyPath)) { $PolicyPath = Join-Path $PSScriptRoot 'HPBIOSPolicy.json' }
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.Client.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.HPBIOS.psm1') -ErrorAction Stop
$ts = $null
try { $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment -ErrorAction Stop } catch { }
$logDirectory = if ($null -ne $ts) { $ts.Value('_SMSTSLogPath') } else { Join-Path $env:WINDIR 'Temp' }
New-Item -Path $logDirectory -ItemType Directory -Force -WhatIf:$false -ErrorAction Stop | Out-Null
$logFile = Join-Path $logDirectory 'Invoke-HPBIOSUpdate.log'
$logger = {
    param($Message, $Severity)
    $line = '<![LOG[{0}]LOG]!><time="{1}+000" date="{2}" component="Invoke-HPBIOSUpdate" context="" type="{3}" thread="{4}" file="">' -f $Message, (Get-Date -Format 'HH:mm:ss.fff'), (Get-Date -Format 'MM-dd-yyyy'), $Severity, $PID
    Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -WhatIf:$false -ErrorAction Stop
    Write-Host $Message
}.GetNewClosure()
try {
    & $logger 'Starting HP BIOS update checks (catalog-signature support; optional updater-version pinning).' '1'
    if ($null -ne $ts -and -not $WhatIfPreference) {
        $ts.Value('DATBIOSRestartRequired') = 'False'
        $ts.Value('DATBIOSVerified') = 'False'
        $ts.Value('DATBIOSFlashExitCode') = ''
        if ($ts.Value('NewBIOSAvailable') -notmatch '^(?i:true|1)$') {
            $ts.Value('DATBIOSResult') = 'NoUpdateSelected'
            & $logger 'No new BIOS was selected by the download step; no firmware tool was launched.' '1'
            exit 0
        }
    }
    if ($null -ne $ts) {
        if (-not $ExpectedVersion) { $ExpectedVersion = $ts.Value('OSDBIOSExpectedVersion') }
        if (-not $ExpectedPlatformIds) { $ExpectedPlatformIds = @($ts.Value('OSDBIOSPlatformIds') -split '[,;\s]+' | Where-Object { $_ }) }
    }
    $passwordPath = $null
    if ($PasswordBin) {
        # A password file is only read from beside this script, never from firmware content.
        if ($PasswordBin -ne [IO.Path]::GetFileName($PasswordBin) -or $PasswordBin -match '[\x00-\x1f:]') { throw 'PasswordBin must be a file name beside this script, not a path.' }
        $passwordPath = Join-Path $PSScriptRoot $PasswordBin
    }
    $policy = Get-OSDHPBIOSPolicy $PolicyPath
    $plan = Get-OSDHPBIOSUpdatePlan -ContentPath $Path -Policy $policy -ExpectedVersion $ExpectedVersion -ExpectedPlatformIds $ExpectedPlatformIds -PasswordPath $passwordPath -Logger $logger
    & $logger "Current BIOS: $($plan.CurrentVersion); selected target: $($plan.TargetVersion)." '1'
    if ($plan.Legacy) { & $logger 'Legacy package: no file-integrity manifest. Using the explicit SCCM version/platform metadata plus HP publisher/utility checks.' '2' }
    $updateParams = @{ Plan = $plan; Policy = $policy; Logger = $logger; WhatIf = [bool]$WhatIfPreference }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $updateParams.Confirm = $PSBoundParameters.Confirm }
    $result = Invoke-OSDHPBIOSUpdate @updateParams
    if ($null -ne $ts -and -not $WhatIfPreference) {
        $ts.Value('DATBIOSFlashExitCode') = [string]$result.ExitCode
        $ts.Value('DATBIOSTargetVersion') = $plan.TargetVersion
        $ts.Value('DATBIOSSuspendedByUs') = [string]$result.SuspendedByUs
        $ts.Value('DATBIOSRestartRequired') = [string]$result.Staged
        $ts.Value('DATBIOSResult') = if ($result.Staged) { 'PendingRestartVerification' } elseif ($result.NoChange) { 'NoChange' } else { 'Declined' }
    }
    if ($result.Staged) { & $logger 'HP updater reported success. Restart through the TS, then verify the actual BIOS version; application is not yet confirmed.' '1' }
    elseif ($result.NoChange) { & $logger 'Installed BIOS is equal or newer. No downgrade or forced re-flash.' '1' }
    elseif (Get-OSDClientProperty $result Declined $false) { & $logger 'Firmware execution was declined. No change was reported.' '2' }
    else { & $logger 'WhatIf: no firmware execution or BitLocker suspension.' '1' }
    exit 0
} catch {
    if ($null -ne $ts -and -not $WhatIfPreference) {
        $ts.Value('DATBIOSRestartRequired') = 'False'
        $ts.Value('DATBIOSResult') = 'FailedOrUnknown'
    }
    & $logger "FATAL: $($_.Exception.Message)" '3'
    exit 1
}
