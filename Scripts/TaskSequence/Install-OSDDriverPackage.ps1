<# Local-content entry point for future maintenance deployments. No vendor Internet access. #>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$ContentPath,
    [ValidateSet('Online', 'Offline')][string]$Mode = 'Online',
    [string]$ImagePath,
    [string]$LogDirectory = (Join-Path $env:WINDIR 'Temp')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.Client.psm1') -ErrorAction Stop
$params = @{ ContentPath = $ContentPath; Mode = $Mode; LogDirectory = $LogDirectory }
if ($ImagePath) { $params.ImagePath = $ImagePath }
if ($PSBoundParameters.ContainsKey('WhatIf')) { $params.WhatIf = $PSBoundParameters.WhatIf }
if ($PSBoundParameters.ContainsKey('Confirm')) { $params.Confirm = $PSBoundParameters.Confirm }
try {
    $result = Invoke-OSDDriverInstall @params
    if ($result.RebootRequired) { exit 3010 }
    exit 0
} catch { Write-Error $_.Exception.Message -ErrorAction Continue; exit 1 }
