<# Run after Setup Windows and ConfigMgr, with NewBIOSAvailable=True and Dell hardware. #>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Path, [string]$PolicyPath)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.DellBIOS.psm1') -ErrorAction Stop
$ts = $null
try { $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment -ErrorAction Stop } catch { }
$logDirectory = if ($null -ne $ts) { $ts.Value('_SMSTSLogPath') } else { Join-Path $env:WINDIR 'Temp' }
if (-not $logDirectory) { $logDirectory = Join-Path $env:WINDIR 'Temp' }
$logPath = Join-Path $logDirectory 'Invoke-DellBIOSUpdate.log'
$logger = { param($Message,$Severity) Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) [$Severity] $Message" -Encoding UTF8 -WhatIf:$false; Write-Host $Message }.GetNewClosure()
try {
    if ($null -ne $ts -and -not $WhatIfPreference) {
        $ts.Value('DATBIOSRestartRequired')='False'; $ts.Value('DATBIOSVerified')='False'
        if ($ts.Value('NewBIOSAvailable') -notmatch '^(?i:true|1)$') { $ts.Value('DATBIOSResult')='NoUpdateSelected'; exit 0 }
    }
    $policy = Get-OSDDellBIOSPolicy $PolicyPath
    $params = @{ContentPath=$Path;Policy=$policy}
    if ($null -ne $ts) { $params.ExpectedVersion=$ts.Value('OSDBIOSExpectedVersion'); $params.ExpectedPlatformIds=@($ts.Value('OSDBIOSPlatformIds') -split '[,;\s]+' | Where-Object { $_ }) }
    $plan = Get-OSDDellBIOSPlan @params
    $onSuspension = {
        param($Suspended)
        if ($null -ne $ts) { $ts.Value('DATBIOSSuspendedByUs')=[string]$Suspended; $ts.Value('DATBIOSTargetVersion')=$plan.TargetVersion; $ts.Value('OSDBIOSPlatformIds')=$plan.PlatformIds -join ',' }
    }.GetNewClosure()
    $updateParams = @{Plan=$plan;Policy=$policy;Logger=$logger;OnSuspension=$onSuspension;WhatIf=[bool]$WhatIfPreference}
    if ($PSBoundParameters.ContainsKey('Confirm')) { $updateParams.Confirm=$PSBoundParameters.Confirm }
    $result = Invoke-OSDDellBIOSUpdate @updateParams
    if ($null -ne $ts -and -not $WhatIfPreference) {
        $ts.Value('DATBIOSFlashExitCode')=[string]$result.ExitCode; $ts.Value('DATBIOSTargetVersion')=$plan.TargetVersion
        $ts.Value('DATBIOSSuspendedByUs')=[string]$result.SuspendedByUs; $ts.Value('DATBIOSRestartRequired')=[string]$result.Staged
        $ts.Value('DATBIOSResult')=if ($result.Staged) {'PendingRestartVerification'} elseif ($result.NoChange) {'NoChange'} else {'Declined'}
    }
    & $logger "Dell BIOS result: staged=$($result.Staged); noChange=$($result.NoChange). Verify the actual version after the TS restart." 1
    exit 0
} catch {
    if ($null -ne $ts -and -not $WhatIfPreference) { $ts.Value('DATBIOSRestartRequired')='False'; $ts.Value('DATBIOSResult')='FailedOrUnknown' }
    & $logger $_.Exception.Message 3
    exit 1
}
