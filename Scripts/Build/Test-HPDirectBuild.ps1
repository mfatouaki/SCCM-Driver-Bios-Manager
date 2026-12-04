<#
.SYNOPSIS
    Run offline regression tests. No HP/ConfigMgr network call or device installation.
.DESCRIPTION
    Requires locally installed Pester 3.4/4.x. Does not install modules.
    Keep this runner for the existing test command; the tests live under Tests.
#>
[CmdletBinding()]
param([string]$OutputPath)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$pester = @(Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge ([version]'3.4.0') -and $_.Version.Major -lt 5 } | Sort-Object Version -Descending)
if ($pester.Count -eq 0) { throw 'Install/copy Pester 3.4/4.x locally before running these offline tests. Pester 5 discovery compatibility is not claimed. No module is downloaded by this script.' }
Import-Module $pester[0].Path -ErrorAction Stop
$params = @{ PassThru = $true; Script = Join-Path $root 'Tests' }
if ($OutputPath) { $params.OutputFile = $OutputPath; $params.OutputFormat = 'NUnitXml' }
$result = Invoke-Pester @params
Write-Host ("Offline regression tests: {0} passed, {1} failed." -f $result.PassedCount, $result.FailedCount)
if ($result.FailedCount -gt 0) { exit 1 }
exit 0
