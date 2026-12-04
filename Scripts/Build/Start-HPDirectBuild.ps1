<# Compatibility entry point for existing ISE commands and the two scheduled jobs. #>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ConfigPath,
    [ValidateSet('Drivers', 'BIOS', 'All')][string]$PackageType,
    [string]$HPCMSLModuleRoot,
    [switch]$KeepStaging
)

if (($PSVersionTable.PSVersion.Major -lt 5) -or
    (($PSVersionTable.PSVersion.Major -eq 5) -and ($PSVersionTable.PSVersion.Minor -lt 1))) {
    throw "Windows PowerShell 5.1 (64 bits) is required. Detected version: $($PSVersionTable.PSVersion)."
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    # $PSScriptRoot is not reliably populated while parameter defaults are evaluated in Windows PowerShell 5.1.
    $ConfigPath = Join-Path $root 'Config\BuildConfig.json'
}
$forward = @{}
foreach ($key in $PSBoundParameters.Keys) { $forward[$key] = $PSBoundParameters[$key] }
$forward.ConfigPath = $ConfigPath
& (Join-Path $PSScriptRoot 'Start-OSDPackageBuild.ps1') @forward
if (-not $?) { exit 1 }
exit 0
