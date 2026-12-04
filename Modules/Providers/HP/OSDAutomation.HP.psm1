# HP is the only enabled provider. Vendor SDK files under Modules\HP stay unmodified.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Common\OSDAutomation.Common.psm1') -ErrorAction Stop

function Get-HPXmlText {
    param([Parameter(Mandatory)][Xml.XmlNode]$Node, [Parameter(Mandatory)][string]$Field)
    $child = $Node.SelectSingleNode("*[local-name()='$Field']")
    if ($null -eq $child) { return '' }
    return $child.InnerText.Trim()
}

function Get-OSDHPDriverCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$WorkRoot, [Parameter(Mandatory)]$LogSession)
    $directory = Join-Path $WorkRoot 'DriverCatalog'
    $cab = Join-Path $directory 'HPClientDriverPackCatalog.cab'
    Write-OSDLog $LogSession 'Retrieving the current HP driver-pack catalogue (metadata only).'
    Invoke-OSDDownload -Uri $Config.Providers.HP.DriverCatalogUrl -Destination $cab -AllowedHosts $Config.Providers.HP.AllowedHosts -RequestTimeoutSeconds $Config.Timeouts.HttpSeconds -TotalTimeoutSeconds $Config.Timeouts.CatalogSeconds -Attempts $Config.Timeouts.HttpAttempts -LogSession $LogSession | Out-Null
    $result = Invoke-OSDProcess -FilePath (Join-Path $env:WINDIR 'System32\expand.exe') -Arguments @($cab, '-F:HPClientDriverPackCatalog.xml', $directory, '-R') -TimeoutSeconds $Config.Timeouts.ExtractionSeconds -LogSession $LogSession
    $xml = Join-Path $directory 'HPClientDriverPackCatalog.xml'
    if ($result.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $xml -PathType Leaf)) { throw "HP catalog extraction failed ($($result.ExitCode))." }
    return Read-OSDSafeXml $xml
}

function Select-OSDHPDriverPackage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][Xml.XmlDocument]$Catalog, [Parameter(Mandatory)]$Model, [Parameter(Mandatory)]$TargetOS, [Parameter(Mandatory)]$Config)
    $root = $Catalog.SelectSingleNode("/*[local-name()='NewDataSet']/*[local-name()='HPClientDriverPackCatalog']")
    if ($null -eq $root) { throw 'HP driver catalog schema was not recognized. No approximate match will be used.' }
    $packs = @($root.SelectNodes("*[local-name()='ProductOSDriverPackList']/*[local-name()='ProductOSDriverPack']"))
    $softpaqs = @($root.SelectNodes("*[local-name()='SoftPaqList']/*[local-name()='SoftPaq']"))
    $selected = @()
    foreach ($platform in $Model.PlatformIds) {
        $matches = @($packs | Where-Object {
            $systemIds = @( (Get-HPXmlText $_ SystemId) -split '[,;\s]+' )
            $osName = Get-HPXmlText $_ OSName
            $arch = Get-HPXmlText $_ Architecture
            $systemIds -contains $platform -and $arch -eq '64-bit' -and
            $osName -match ('^' + [regex]::Escape($TargetOS.Family) + '\s+64-bit,\s*' + [regex]::Escape($TargetOS.Release) + '$')
        })
        if ($matches.Count -eq 0) { throw "HP has no exact driver-pack entry for platform $platform, $($TargetOS.Label), $($TargetOS.Architecture). No OS fallback was enabled." }
        $candidates = @()
        foreach ($match in $matches) {
            $id = Get-HPXmlText $match SoftPaqId
            $records = @($softpaqs | Where-Object { (Get-HPXmlText $_ Id) -ieq $id })
            if ($records.Count -ne 1 -or $id -notmatch '^sp\d+$') { throw 'Driver pack SoftPaq reference is missing or ambiguous.' }
            $record = $records[0]
            $version = Get-HPXmlText $record Version
            $url = Get-HPXmlText $record Url
            ConvertTo-OSDVersionParts $version | Out-Null
            Assert-OSDHttpsUri $url $Config.Providers.HP.AllowedHosts | Out-Null
            $date = [DateTime]::Parse((Get-HPXmlText $record DateReleased), [Globalization.CultureInfo]::InvariantCulture)
            $candidates += [pscustomobject]@{
                OEM = 'HP'; Type = 'Drivers'; SoftPaqId = $id; Version = $version; Url = $url
                ReleaseDate = $date.ToString('yyyy-MM-dd'); ExpectedSize = [long](Get-HPXmlText $record Size)
                SHA256 = Get-HPXmlText $record SHA256; PlatformIds = @($Model.PlatformIds)
            }
        }
        $latest = $null
        foreach ($candidate in $candidates) {
            if ($null -eq $latest -or (Compare-OSDVersion $candidate.Version $latest.Version) -gt 0) { $latest = $candidate }
            elseif ((Compare-OSDVersion $candidate.Version $latest.Version) -eq 0 -and $candidate.SoftPaqId -ne $latest.SoftPaqId) { throw 'Multiple driver packs have the same version for this target; refusing an arbitrary choice.' }
        }
        $selected += $latest
    }
    if (@($selected.SoftPaqId | Select-Object -Unique).Count -ne 1) { throw 'Configured platform IDs use different driver packs. Split this model into separate model entries.' }
    return $selected[0]
}

function Get-OSDHPBIOSPackage {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Model, [Parameter(Mandatory)]$TargetOS, [Parameter(Mandatory)][string]$WorkRoot, [Parameter(Mandatory)]$LogSession)
    $worker = Join-Path $PSScriptRoot 'Read-HPBIOSCatalog.ps1'
    $selected = @()
    foreach ($platform in $Model.PlatformIds) {
        Write-OSDLog $LogSession "Querying HP BIOS recommendations: $platform, $($TargetOS.Label), limit $($Config.Timeouts.CatalogSeconds)s."
        $cache = Join-Path $WorkRoot ('BIOSCatalog-' + $platform)
        $result = Invoke-OSDProcess -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -Arguments @(
            '-NoProfile', '-NonInteractive', '-File', $worker, '-ModuleRoot', $Config.Providers.HP.ModuleRoot,
            '-ModuleVersion', $Config.Providers.HP.ModuleVersion, '-Platform', $platform,
            '-OS', ('win' + $TargetOS.Major), '-OSVersion', $TargetOS.Release, '-CachePath', $cache,
            '-ReferenceUrl', $Config.Providers.HP.ReferenceUrl
        ) -WorkingDirectory $WorkRoot -TimeoutSeconds $Config.Timeouts.CatalogSeconds -LogSession $LogSession
        if ($result.ExitCode -ne 0) { throw "HP BIOS discovery failed for $platform. $($result.StandardError.Trim()) $($result.StandardOutput.Trim())" }
        $parsedRecords = $result.StandardOutput | ConvertFrom-Json -ErrorAction Stop
        $records = @($parsedRecords)
        if ($records.Count -eq 0) { throw "No BIOS SoftPaq was returned for platform $platform and $($TargetOS.Label)." }
        $latest = $null
        foreach ($record in $records) {
            if ([string]$record.Id -notmatch '^sp\d+$') { throw 'Invalid HP BIOS SoftPaq ID.' }
            ConvertTo-OSDVersionParts ([string]$record.Version) | Out-Null
            Assert-OSDHttpsUri ([string]$record.Url) $Config.Providers.HP.AllowedHosts | Out-Null
            $date = [DateTime]::Parse([string]$record.ReleaseDate, [Globalization.CultureInfo]::InvariantCulture)
            $candidate = [pscustomobject]@{
                OEM = 'HP'; Type = 'BIOS'; SoftPaqId = [string]$record.Id; Version = [string]$record.Version
                Url = [string]$record.Url; ReleaseDate = $date.ToString('yyyy-MM-dd')
                ExpectedSize = [long](Get-OSDProperty $record Size 0); SHA256 = [string](Get-OSDProperty $record SHA256 '')
                FirmwareFamily = if ([string](Get-OSDProperty $record Name '') -match '\(([A-Z][A-Z0-9_-]+)\)\s*$') { $Matches[1] } else { '' }
                PlatformIds = @($Model.PlatformIds)
            }
            if ($null -eq $latest -or (Compare-OSDVersion $candidate.Version $latest.Version) -gt 0) { $latest = $candidate }
            elseif ((Compare-OSDVersion $candidate.Version $latest.Version) -eq 0 -and $candidate.SoftPaqId -ne $latest.SoftPaqId) { throw 'Equal-version BIOS SoftPaqs are ambiguous; no arbitrary release-date selection will be made.' }
        }
        $selected += $latest
    }
    if (@($selected.SoftPaqId | Select-Object -Unique).Count -ne 1) { throw 'The configured platforms do not share the same BIOS SoftPaq. Split this model configuration; never share incompatible firmware.' }
    return $selected[0]
}

function Expand-OSDHPSoftPaq {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Candidate, [Parameter(Mandatory)][string]$WorkRoot, [Parameter(Mandatory)]$LogSession)
    $softpaq = Join-Path $WorkRoot ($Candidate.SoftPaqId + '.exe')
    $content = Join-Path $WorkRoot 'Content'
    Write-OSDLog $LogSession "Downloading HP $($Candidate.Type) $($Candidate.SoftPaqId), version $($Candidate.Version)."
    Invoke-OSDDownload -Uri $Candidate.Url -Destination $softpaq -AllowedHosts $Config.Providers.HP.AllowedHosts -RequestTimeoutSeconds $Config.Timeouts.HttpSeconds -TotalTimeoutSeconds $Config.Timeouts.DownloadSeconds -Attempts $Config.Timeouts.HttpAttempts -ExpectedSize $Candidate.ExpectedSize -SHA256 $Candidate.SHA256 -LogSession $LogSession | Out-Null
    Assert-OSDVendorSignature $softpaq -OEM HP
    $Candidate.SHA256 = (Get-FileHash -LiteralPath $softpaq -Algorithm SHA256).Hash
    if (Test-Path -LiteralPath $content) { throw 'SoftPaq extraction folder must be new and empty.' }
    Write-OSDLog $LogSession "Extracting $($Candidate.SoftPaqId), limit $($Config.Timeouts.ExtractionSeconds)s."
    $result = Invoke-OSDProcess -FilePath $softpaq -Arguments @('-e', '-f', $content, '-s') -WorkingDirectory $WorkRoot -TimeoutSeconds $Config.Timeouts.ExtractionSeconds -LogSession $LogSession
    # Some HP SoftPaqs return 1168 after extracting their payload.
    $biosExtractionWarning = $Candidate.Type -eq 'BIOS' -and $result.ExitCode -eq 1168
    $driverExtractionAccepted = $Candidate.Type -eq 'Drivers' -and $result.ExitCode -eq 1168
    if ($result.ExitCode -ne 0 -and -not ($biosExtractionWarning -or $driverExtractionAccepted)) { throw "HP SoftPaq extraction failed (exit $($result.ExitCode)). $($result.StandardError)" }
    if (-not (Test-Path -LiteralPath $content -PathType Container)) { throw 'HP SoftPaq completed without creating its extraction folder.' }
    Assert-OSDNoReparsePoint $content -Recurse
    $files = @(Get-ChildItem -LiteralPath $content -File -Recurse -Force -ErrorAction Stop)
    if ($Candidate.Type -eq 'Drivers' -and @($files | Where-Object { $_.Extension -eq '.inf' -and $_.Length -gt 0 }).Count -eq 0) { throw 'Extracted HP driver pack contains no nonempty INF files.' }
    # A successful native return code is not proof of usable firmware content.
    # Apply the same payload checks to normal extraction and HP's 1168 case.
    if ($Candidate.Type -eq 'BIOS') {
        $payloads = @($files | Where-Object { $_.Extension -eq '.bin' -and $_.Length -gt 0 })
        $updaters = @($files | Where-Object { $_.Name -in @('HpFirmwareUpdRec64.exe', 'HPBIOSUPDREC64.exe') -and $_.Length -gt 0 })
        if ($payloads.Count -eq 0 -or $updaters.Count -eq 0) {
            throw "HP BIOS extraction returned $($result.ExitCode) without a nonempty BIOS payload and supported x64 updater."
        }
        foreach ($updater in $updaters) { Assert-OSDVendorSignature $updater.FullName -OEM HP }
        if ($biosExtractionWarning) { Write-OSDLog $LogSession 'HP BIOS extraction returned 1168; nonempty BIOS payload and HP-signed x64 updater validated. Continuing with content integrity checks.' Warning }
    }
    return $content
}

Export-ModuleMember -Function Get-OSDHPDriverCatalog, Select-OSDHPDriverPackage, Get-OSDHPBIOSPackage, Expand-OSDHPSoftPaq
