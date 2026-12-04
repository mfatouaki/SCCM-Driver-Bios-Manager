# Deploy this file beside the Task Sequence scripts. No HP Internet access on clients.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OSDClientProperty {
    param([AllowNull()]$Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $Default
}

function ConvertTo-OSDBIOSVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Value)
    $text = $Value.Trim().TrimEnd('.') -replace '^(?i:[A-Z][A-Z0-9_-]*\s+Ver\.?\s*)', ''
    if ($text -match '^(?i:F)\.(\d+)$') { return [version]("0.$($Matches[1]).0.0") }
    if ($text -notmatch '^\d+(?:\.\d+){1,3}$') { throw "Unknown BIOS version format '$Value'. No downgrade or update will be guessed." }
    $parts = @($text.Split('.'))
    while ($parts.Count -lt 4) { $parts += '0' }
    return [version]($parts -join '.')
}

function Get-OSDClientHardware {
    [CmdletBinding()]
    param()
    $system = Get-CimInstance -ClassName Win32_ComputerSystem -OperationTimeoutSec 20 -ErrorAction Stop
    $boards = @(Get-CimInstance -ClassName Win32_BaseBoard -OperationTimeoutSec 20 -ErrorAction Stop)
    $bios = Get-CimInstance -ClassName Win32_BIOS -OperationTimeoutSec 20 -ErrorAction Stop
    $oem = switch -Regex ([string]$system.Manufacturer) {
        '^(?i:HP|HP Inc\.?|Hewlett-Packard|Hewlett-Packard Company)$' { 'HP'; break }
        '^(?i:Dell|Dell Inc\.?|Dell Computer Corporation)$' { 'Dell'; break }
        default { ([string]$system.Manufacturer).Trim() }
    }
    $ids = if ($oem -eq 'Dell') { @(Get-OSDDellPlatformId) } else { @($boards | ForEach-Object { ([string]$_.Product).Trim().ToUpperInvariant() } | Select-Object -Unique) }
    [pscustomobject]@{ OEM = $oem; Model = [string]$system.Model; PlatformIds = $ids; BIOSVersion = [string]$bios.SMBIOSBIOSVersion }
}

function Get-OSDDellPlatformId {
    # Dell catalog systemID is SystemSKU, not motherboard Product or service tag.
    $system = Get-CimInstance -ClassName Win32_ComputerSystem -OperationTimeoutSec 20 -ErrorAction Stop
    $sku = ([string](Get-OSDClientProperty $system SystemSKUNumber '')).Trim().ToUpperInvariant()
    if ($sku -notmatch '^[A-F0-9]{4}$') { throw 'A unique Dell four-digit SystemSKU could not be read.' }
    return $sku
}

function Get-OSDHPPlatformId {
    # HP catalog platform IDs are Win32_BaseBoard.Product, NOT SystemSKUNumber.
    $boards = @(Get-CimInstance -ClassName Win32_BaseBoard -OperationTimeoutSec 20 -ErrorAction Stop)
    $ids = @($boards | ForEach-Object { ([string]$_.Product).Trim().ToUpperInvariant() } | Select-Object -Unique)
    if ($ids.Count -ne 1 -or $ids[0] -notmatch '^[A-F0-9]{4}$') { throw 'A unique HP platform ID could not be read. Model-only matching will not be guessed.' }
    return $ids[0]
}

function Assert-OSDClientLocalPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [switch]$Recurse)
    if ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path -match '[\x00-\x1f]') { throw 'Package content must be downloaded to a local absolute path.' }
    $full = [IO.Path]::GetFullPath($Path)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    $current = $item
    while ($null -ne $current) {
        if (($current.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Package path contains a reparse point: '$($current.FullName)'." }
        $current = if ($current -is [IO.DirectoryInfo]) { $current.Parent } else { $current.Directory }
    }
    if ($Recurse -and $item.PSIsContainer) {
        $queue = New-Object 'System.Collections.Generic.Queue[string]'; $queue.Enqueue($full)
        while ($queue.Count -gt 0) {
            foreach ($entry in @(Get-ChildItem -LiteralPath $queue.Dequeue() -Force -ErrorAction Stop)) {
                if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Package content contains a reparse point: '$($entry.FullName)'." }
                if ($entry.PSIsContainer) { $queue.Enqueue($entry.FullName) }
            }
        }
    }
    return $full
}

function Read-OSDClientManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContentPath, [ValidateSet('Drivers', 'BIOS')][string]$Type, [switch]$AllowLegacy, $Hardware)
    $root = Assert-OSDClientLocalPath $ContentPath -Recurse
    if ($root.Length -le 3) { throw 'Use a dedicated package content folder, not a drive root.' }
    $path = Join-Path $root 'OSDPackage.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        if ($AllowLegacy) { return $null }
        throw 'OSDPackage.json is required for this installation. Use a package built by the new provider.'
    }
    if ((Get-Item -LiteralPath $path).Length -gt 16777216) { throw 'Package manifest is unexpectedly large.' }
    $manifest = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ([int]$manifest.SchemaVersion -ne 2 -or $manifest.Type -ne $Type -or $manifest.OEM -notin @('HP','Dell') -or $manifest.Architecture -ne 'x64') { throw 'Package manifest schema, type, OEM or architecture was not recognized.' }
    if ($null -eq $Hardware) { $Hardware = Get-OSDClientHardware }
    $ids = @($manifest.PlatformIds)
    if ($ids.Count -eq 0 -or @($ids | Where-Object { $_ -notmatch '^[A-Fa-f0-9]{4}$' }).Count -gt 0 -or
        $Hardware.OEM -ne $manifest.OEM -or @($Hardware.PlatformIds | Where-Object { $ids -contains $_ }).Count -eq 0) {
        throw 'The package platform/OEM does not match this device.'
    }
    $files = @($manifest.Files); $seen = @{}
    if ($files.Count -eq 0) { throw 'Package manifest has no content files.' }
    foreach ($file in $files) {
        $relative = [string]$file.Path
        if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or $relative -match '(^|[\\/])\.\.?([\\/]|$)|[\x00-\x1f:]' -or $relative -ieq 'OSDPackage.json') { throw 'Manifest contains an unsafe relative file path.' }
        $resolved = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not $resolved.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) -or $seen.ContainsKey($resolved)) { throw 'Manifest contains an outside-scope or duplicate file.' }
        $seen[$resolved] = $true
        $item = Get-Item -LiteralPath $resolved -Force -ErrorAction Stop
        if ($item.PSIsContainer -or $item.Length -ne [long]$file.Size -or [string]$file.SHA256 -notmatch '^[A-Fa-f0-9]{64}$' -or
            (Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash -ine $file.SHA256) { throw "Package content integrity failed: '$relative'." }
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction Stop)) {
        if ($file.FullName -ine $path -and -not $seen.ContainsKey($file.FullName)) { throw "Unlisted content file in the downloaded package: '$($file.Name)'." }
    }
    return $manifest
}

function Assert-OSDClientHPExecutable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [switch]$AllowWindowsCatalog, [scriptblock]$Logger)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    $status = [string]$signature.Status
    $type = [string](Get-OSDClientProperty $signature SignatureType 'Unknown')
    $subject = [string](Get-OSDClientProperty $signature.SignerCertificate Subject '')
    $message = [string](Get-OSDClientProperty $signature StatusMessage '')
    $details = "File='$Path'; Status=$status; SignatureType=$type; Signer='$subject'; Message='$message'."
    if ($status -ne 'Valid' -or $null -eq $signature.SignerCertificate) {
        throw "Windows could not validate the firmware executable signature. $details"
    }
    $hpPublisher = $subject -match '(?i)(?:^|,\s*)O=(?:"?HP Inc\.?"?|"?Hewlett-Packard(?: Company| Development Company,? L\.P\.)?"?)(?:,|$)'
    # Get-AuthenticodeSignature prefers an installed Windows catalog over the
    # embedded HP signature. A catalog signed by Microsoft's hardware publisher
    # is legitimate here: the caller has already verified the HP package's
    # platform and every file's SHA-256 against its build manifest.
    $windowsHardwareCatalog = $AllowWindowsCatalog -and $type -eq 'Catalog' -and
        $subject -match '(?i)(?:^|,\s*)CN="?Microsoft Windows Hardware Compatibility Publisher"?(?:,|$)' -and
        $subject -match '(?i)(?:^|,\s*)O="?Microsoft Corporation"?(?:,|$)'
    if (-not $hpPublisher -and -not $windowsHardwareCatalog) {
        throw "The firmware executable signature is valid, but its publisher is not recognized for this HP package. $details"
    }
    if ($null -ne $Logger) {
        $accepted = if ($windowsHardwareCatalog) { 'Microsoft hardware catalog, with HP package manifest verified' } else { 'HP publisher' }
        & $Logger "Firmware signature accepted ($accepted). $details" '1'
    }
}

function ConvertTo-OSDClientArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -match '[\x00\r\n]') { throw 'Invalid process argument.' }
    return '"' + ([regex]::Replace([regex]::Replace($Value, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1')) + '"'
}

function Invoke-OSDClientProcess {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments = @(), [string]$RawArguments,
        [string]$WorkingDirectory, [ValidateRange(1, 21600)][int]$TimeoutSeconds = 1800, [string]$OutputPath)
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $FilePath
    $start.Arguments = if ($PSBoundParameters.ContainsKey('RawArguments')) { $RawArguments } else { @($Arguments | ForEach-Object { ConvertTo-OSDClientArgument $_ }) -join ' ' }
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true; $start.WindowStyle = 'Hidden'
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    if ($WorkingDirectory) { $start.WorkingDirectory = $WorkingDirectory }
    $process = New-Object Diagnostics.Process; $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw 'Could not start the installation process.' }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
        $nextProgress = 30
        while ($true) {
            $wait = [int][Math]::Max(1, [Math]::Min(1000, ($TimeoutSeconds * 1000) - $timer.Elapsed.TotalMilliseconds))
            if ($process.WaitForExit($wait)) { break }
            if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                # Never kill a driver/firmware installer. Result is unknown, NOT successful.
                throw "Installation wait exceeded ${TimeoutSeconds}s (PID $($process.Id)). The process was NOT killed. Do not reboot while firmware tooling is running; inspect its logs before continuing."
            }
            if ($timer.Elapsed.TotalSeconds -ge $nextProgress) {
                $progress = "Installer still running: PID $($process.Id), $([int]$timer.Elapsed.TotalSeconds)s elapsed (limit ${TimeoutSeconds}s)."
                Write-Host $progress
                if ($OutputPath) { $progress | Add-Content -LiteralPath $OutputPath -Encoding UTF8 -ErrorAction Stop }
                $nextProgress += 30
            }
        }
        $remaining = [int][Math]::Max(1, ($TimeoutSeconds * 1000) - $timer.Elapsed.TotalMilliseconds)
        if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout, $stderr), $remaining)) { throw 'Installer exited but its output handles stayed open past the deadline. The result is not accepted as success.' }
        $output = $stdout.GetAwaiter().GetResult(); $errorText = $stderr.GetAwaiter().GetResult()
        if ($OutputPath) { @($output, $errorText) | Add-Content -LiteralPath $OutputPath -Encoding UTF8 -ErrorAction Stop }
        [pscustomobject]@{ ExitCode = [int]$process.ExitCode; StandardOutput = $output; StandardError = $errorText }
    } finally { $process.Dispose() }
}

function Get-OSDODataQuery {
    param([Parameter(Mandatory)][Uri]$Uri)
    $values = @{}
    foreach ($part in $Uri.Query.TrimStart('?').Split('&')) {
        if (-not $part) { continue }
        $pair = $part.Split('=', 2)
        $key = [Uri]::UnescapeDataString($pair[0].Replace('+', ' '))
        if ($values.ContainsKey($key)) { throw 'Duplicate OData query parameter.' }
        $values[$key] = if ($pair.Count -gt 1) { [Uri]::UnescapeDataString($pair[1].Replace('+', ' ')) } else { '' }
    }
    return $values
}

function New-OSDAdminPackageResource {
    param([Parameter(Mandatory)][string]$NameFilter, [string]$Manufacturer)
    if ([string]::IsNullOrWhiteSpace($NameFilter) -or $NameFilter.Length -gt 128 -or $NameFilter -match '[\x00-\x1f]') { throw 'Invalid package name filter.' }
    $filter = "contains(Name,'$($NameFilter.Replace("'", "''"))')"
    $oem = switch -Regex ($Manufacturer) {
        '^(?i:HP|HP Inc\.?|Hewlett-Packard|Hewlett-Packard Company)$' { 'HP'; break }
        '^(?i:Dell|Dell Inc\.?|Dell Computer Corporation)$' { 'Dell'; break }
        '^(?i:Lenovo)$' { 'Lenovo'; break }
        default { '' } # Preserve existing legacy hypervisor/manufacturer matching paths.
    }
    if ($oem) { $filter += " and Manufacturer eq '$oem'" }
    return '/SMS_Package?$filter=' + [Uri]::EscapeDataString($filter)
}

function ConvertTo-OSDClientDriverVersionParts {
    param([Parameter(Mandatory)][string]$Value)
    # Same six-part contract as Common/ConvertTo-OSDVersionParts. Tested for parity.
    if ($Value.Trim() -match '^(?i:A)(\d+)$') { return @(0L, 0L, 0L, 0L, 1L, [long]$Matches[1]) }
    if ($Value.Trim().TrimEnd('.') -notmatch '^(\d+(?:\.\d+){0,3})(?:\s+([A-Za-z])(?:\s+(\d+))?)?$') { throw "Unknown driver pack version '$Value'. Add a reviewed parser instead of choosing by date." }
    $number = $Matches[1]; $revision = $Matches[2]; $build = $Matches[3]
    $parts = @(0L, 0L, 0L, 0L, 0L, 0L); $numbers = @($number.Split('.'))
    for ($index = 0; $index -lt $numbers.Count; $index++) { $parts[$index] = [long]$numbers[$index] }
    if ($revision) { $parts[4] = [int][char]$revision.ToUpperInvariant() - [int][char]'A' + 1 }
    if ($build) { $parts[5] = [long]$build }
    return $parts
}

function Compare-OSDClientDriverVersion {
    param([Parameter(Mandatory)][string]$Candidate, [Parameter(Mandatory)][string]$Current)
    $left = @(ConvertTo-OSDClientDriverVersionParts $Candidate); $right = @(ConvertTo-OSDClientDriverVersionParts $Current)
    for ($index = 0; $index -lt $left.Count; $index++) {
        if ($left[$index] -gt $right[$index]) { return 1 }
        if ($left[$index] -lt $right[$index]) { return -1 }
    }
    return 0
}

function Select-OSDLatestDriverPackage {
    param([Parameter(Mandatory)][object[]]$Packages, [string]$PreferredModel, [switch]$PreferNewestOSRelease, [ValidateSet('HP','Dell')][string]$OEM = 'HP')
    $scope = @($Packages)
    $manufacturers = if ($OEM -eq 'HP') { @('HP','Hewlett-Packard') } else { @('Dell') }
    if ($scope.Count -eq 0 -or @($scope | Where-Object { $_.Manufacturer -notin $manufacturers }).Count -gt 0) { throw "$OEM driver selection requires already-matched $OEM packages." }
    if ($PreferNewestOSRelease) {
        $ranked = @($scope | ForEach-Object {
            $release = [string]$_.OSVersion
            if ($release -match '^(\d{2})H([12])$') { $rank = [int]$Matches[1] * 10 + [int]$Matches[2] }
            elseif ($release -match '^(\d{2})(0[1-9]|1[0-2])$') { $rank = [int]$Matches[1] * 10 + $(if ([int]$Matches[2] -le 6) { 1 } else { 2 }) }
            else { throw "Unknown Windows fallback release '$release'." }
            [pscustomobject]@{ Package = $_; Rank = $rank }
        })
        $newest = ($ranked | Measure-Object -Property Rank -Maximum).Maximum
        $scope = @($ranked | Where-Object { $_.Rank -eq $newest } | ForEach-Object { $_.Package })
    }
    if ($PreferredModel) {
        $prefix = '^(?i:' + [regex]::Escape($OEM) + ')\s+'
        $model = $PreferredModel.Trim() -replace $prefix, ''
        $exactModel = @($scope | Where-Object { (([string](Get-OSDClientProperty $_ 'Model' '')).Trim() -replace $prefix, '') -ieq $model })
        if ($exactModel.Count -gt 0) { $scope = $exactModel }
    }
    $latest = $null; $ties = @()
    foreach ($package in $scope) {
        $version = [string]$package.PackageVersion
        $null = ConvertTo-OSDClientDriverVersionParts $version
        $comparison = if ($null -eq $latest) { 1 } else { Compare-OSDClientDriverVersion $version ([string]$latest.PackageVersion) }
        if ($comparison -gt 0) { $latest = $package; $ties = @($package) }
        elseif ($comparison -eq 0) { $ties += $package }
    }
    if (@($ties | Select-Object -ExpandProperty PackageID -Unique).Count -gt 1) { throw "Equal latest-version $OEM driver packages are ambiguous. Resolve duplicates in the matched model/OS scope." }
    return $latest
}

function Select-OSDLatestHPDriverPackage {
    param([Parameter(Mandatory)][object[]]$Packages, [string]$PreferredModel, [switch]$PreferNewestOSRelease)
    Select-OSDLatestDriverPackage @PSBoundParameters -OEM HP
}

function Select-OSDLatestDellDriverPackage {
    param([Parameter(Mandatory)][object[]]$Packages, [string]$PreferredModel, [switch]$PreferNewestOSRelease)
    Select-OSDLatestDriverPackage @PSBoundParameters -OEM Dell
}

function Select-OSDLatestBIOSPackage {
    param([Parameter(Mandatory)][object[]]$Packages)
    $latest = $null; $latestVersion = $null; $ties = @()
    foreach ($package in $Packages) {
        $version = ConvertTo-OSDBIOSVersion ([string]$package.Version)
        if ($null -eq $latest -or $version -gt $latestVersion) { $latest = $package; $latestVersion = $version; $ties = @($package) }
        elseif ($version -eq $latestVersion) { $ties += $package }
    }
    if ($null -eq $latest) { throw 'No comparable BIOS package was found.' }
    if (@($ties | Select-Object -ExpandProperty PackageID -Unique).Count -gt 1) { throw 'Equal latest-version BIOS packages are ambiguous; resolve the duplicates before flashing.' }
    return $latest
}

function Read-OSDClientSafeXml {
    param([Parameter(Mandatory)][string]$Path)
    $settings = New-Object Xml.XmlReaderSettings
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit; $settings.XmlResolver = $null
    $settings.MaxCharactersInDocument = 64000000
    $reader = [Xml.XmlReader]::Create($Path, $settings)
    try { $doc = New-Object Xml.XmlDocument; $doc.XmlResolver = $null; $doc.Load($reader); return ,$doc }
    finally { $reader.Dispose() }
}

function Resolve-OSDAdminServicePage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][Uri]$FirstUri, [Parameter(Mandatory)][string]$NextLink)
    $next = New-Object Uri($FirstUri, $NextLink)
    if ($next.Scheme -ne 'https' -or $next.Authority -ine $FirstUri.Authority -or $next.AbsolutePath -ine $FirstUri.AbsolutePath -or $next.UserInfo -or $next.Fragment) { throw 'AdminService continuation left the original endpoint/resource scope.' }
    $original = Get-OSDODataQuery $FirstUri; $query = Get-OSDODataQuery $next
    if (-not $original.ContainsKey('$filter') -or [string]::IsNullOrWhiteSpace($original['$filter'])) { throw 'An explicit AdminService filter is required.' }
    if ($query.ContainsKey('$filter')) {
        if ($query['$filter'] -cne $original['$filter']) { throw 'AdminService continuation changed the original scope filter.' }
    } else {
        # Some providers omit the original filter when returning a skip token.
        # Preserve it explicitly, instead of silently broadening the next request.
        $separator = if ($next.Query) { '&' } else { '?' }
        $next = [Uri]($next.AbsoluteUri + $separator + '$filter=' + [Uri]::EscapeDataString($original['$filter']))
    }
    return $next
}

function Initialize-OSDScopedTlsType {
    if ('OSDScopedTlsValidation' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public static class OSDScopedTlsValidation {
    private static RemoteCertificateValidationCallback previous;
    private static RemoteCertificateValidationCallback callback;
    public static void Enable(string host, string thumbprint) {
        if (callback != null) throw new InvalidOperationException("TLS pin scope is already active.");
        previous = ServicePointManager.ServerCertificateValidationCallback;
        callback = delegate(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
            var request = sender as HttpWebRequest;
            if (request == null || !String.Equals(request.RequestUri.DnsSafeHost, host, StringComparison.OrdinalIgnoreCase))
                return errors == SslPolicyErrors.None;
            if (certificate == null || (errors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0) return false;
            var cert = new X509Certificate2(certificate);
            if (DateTime.Now < cert.NotBefore || DateTime.Now > cert.NotAfter) return false;
            return String.Equals(cert.Thumbprint, thumbprint, StringComparison.OrdinalIgnoreCase);
        };
        ServicePointManager.ServerCertificateValidationCallback = callback;
    }
    public static void Disable() {
        if (ServicePointManager.ServerCertificateValidationCallback == callback)
            ServicePointManager.ServerCertificateValidationCallback = previous;
        callback = null; previous = null;
    }
}
'@
}

function Invoke-OSDAdminServiceGet {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUri, [Parameter(Mandatory)][string]$Resource,
        [PSCredential]$Credential, [hashtable]$Headers, [string]$CertificateThumbprint,
        [ValidateRange(5, 300)][int]$TimeoutSeconds = 90, [ValidateRange(5, 1800)][int]$TotalTimeoutSeconds = 300,
        [ValidateRange(1, 1000)][int]$MaxPages = 100,
        [scriptblock]$Logger)
    $first = [Uri]($BaseUri.TrimEnd('/') + '/' + $Resource.TrimStart('/'))
    if ($first.Scheme -ne 'https' -or $first.UserInfo -or $first.Fragment -or $first.AbsolutePath -notmatch '/SMS_[A-Za-z0-9_]+$') { throw 'AdminService must use an HTTPS SMS resource endpoint.' }
    $query = Get-OSDODataQuery $first
    if (-not $query.ContainsKey('$filter') -or [string]::IsNullOrWhiteSpace($query['$filter'])) { throw 'Unfiltered AdminService enumeration is not allowed.' }
    if ($null -ne $Credential -and $null -ne $Headers) { throw 'Use exactly one configured authentication context.' }
    $pinned = $false
    try {
        if (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
            $thumbprint = ($CertificateThumbprint -replace '[\s\u200e\u200f]', '').ToUpperInvariant()
            if ($thumbprint -notmatch '^[A-F0-9]{40}$') { throw 'The configured AdminService SHA-1 certificate thumbprint is invalid.' }
            Initialize-OSDScopedTlsType
            [OSDScopedTlsValidation]::Enable($first.DnsSafeHost, $thumbprint); $pinned = $true
        }
        $seen = @{}; $next = $first; $items = New-Object 'System.Collections.Generic.List[object]'
        $deadline = [DateTime]::UtcNow.AddSeconds($TotalTimeoutSeconds)
        for ($page = 1; $page -le $MaxPages; $page++) {
            if ($seen.ContainsKey($next.AbsoluteUri)) { throw 'AdminService returned a continuation loop.' }
            $seen[$next.AbsoluteUri] = $true
            if ($null -ne $Logger) { & $Logger "AdminService page $page (bounded HTTPS request, original filter preserved)." '1' }
            $remaining = [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalSeconds)
            if ($remaining -le 0) { throw 'AdminService retrieval exceeded its total wait limit.' }
            $params = @{ Uri = $next.AbsoluteUri; Method = 'Get'; TimeoutSec = [Math]::Min($TimeoutSeconds, $remaining); MaximumRedirection = 0; ErrorAction = 'Stop' }
            if ($null -ne $Credential) { $params.Credential = $Credential }
            if ($null -ne $Headers) { $params.Headers = $Headers }
            # 401/403 fail immediately. Never guess domains or try another identity.
            $response = Invoke-RestMethod @params
            foreach ($item in @(Get-OSDClientProperty $response value @())) { $items.Add($item) }
            $link = [string](Get-OSDClientProperty $response '@odata.nextLink' (Get-OSDClientProperty $response 'odata.nextLink' ''))
            if (-not $link) { return $items.ToArray() }
            $next = Resolve-OSDAdminServicePage $first $link
        }
        throw 'AdminService pagination exceeded the configured limit.'
    } finally { if ($pinned) { [OSDScopedTlsValidation]::Disable() } }
}

function Assert-OSDClientAdministrator {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run installation as Administrator/SYSTEM.' }
}

function Invoke-OSDDriverInstall {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$ContentPath, [ValidateSet('Offline', 'Online')][string]$Mode = 'Online',
        [string]$ImagePath, [string]$LogDirectory = (Join-Path $env:WINDIR 'Temp'),
        [switch]$AllowLegacyPackage, [scriptblock]$Logger)
    if (-not [Environment]::Is64BitProcess) { throw 'Driver installation requires 64-bit PowerShell.' }
    $root = Assert-OSDClientLocalPath $ContentPath -Recurse
    $manifest = Read-OSDClientManifest $root -Type Drivers -AllowLegacy:$AllowLegacyPackage
    if ($null -eq $manifest -and $null -ne $Logger) { & $Logger 'Legacy driver content has no integrity manifest; compatibility mode is being used.' '2' }
    if ($Mode -eq 'Online') {
        if (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT') { throw 'Online driver updates are not supported in WinPE.' }
        if ($null -ne $manifest) {
            $current = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
            $major = if ([int]$current.CurrentBuildNumber -ge 22000) { 'Windows 11' } else { 'Windows 10' }
            if ($manifest.TargetOS -ne "$major $($current.DisplayVersion)") { throw 'Driver pack OS release does not match this running Windows installation.' }
        }
    } else {
        if ([string]::IsNullOrWhiteSpace($ImagePath)) { throw 'Offline driver injection requires the Windows image path.' }
        $image = Assert-OSDClientLocalPath $ImagePath
        if (-not (Test-Path -LiteralPath (Join-Path $image 'Windows\System32') -PathType Container)) { throw 'The offline target is not a Windows image.' }
        if ($image.TrimEnd('\') -ieq $env:SystemDrive.TrimEnd('\')) { throw 'Use Online mode to update the running Windows system.' }
    }
    $infs = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.inf' -ErrorAction Stop)
    if ($infs.Count -eq 0) { throw 'The driver package contains no INF files.' }
    if (-not $PSCmdlet.ShouldProcess($root, "Install drivers in $Mode mode")) { return [pscustomobject]@{ Changed = $false; RebootRequired = $false; Planned = $true } }
    Assert-OSDClientAdministrator
    New-Item -Path $LogDirectory -ItemType Directory -Force -ErrorAction Stop | Out-Null
    $reboot = $false; $changed = $false; $noChange = 0
    if ($Mode -eq 'Offline') {
        $result = Invoke-OSDClientProcess -FilePath (Join-Path $env:WINDIR 'System32\dism.exe') -Arguments @("/Image:$($image.TrimEnd('\'))\", '/Add-Driver', "/Driver:$root", '/Recurse') -OutputPath (Join-Path $LogDirectory 'Install-Drivers.txt')
        if ($result.ExitCode -notin @(0, 3010)) { throw "DISM driver injection failed: $($result.ExitCode). See Install-Drivers.txt and DISM.log." }
        $changed = $true; $reboot = $result.ExitCode -eq 3010
    } else {
        foreach ($inf in $infs) {
            $result = Invoke-OSDClientProcess -FilePath (Join-Path $env:WINDIR 'System32\pnputil.exe') -Arguments @('/add-driver', $inf.FullName, '/install') -OutputPath (Join-Path $LogDirectory 'Install-Drivers.txt')
            switch ($result.ExitCode) {
                0 { $changed = $true }
                3010 { $changed = $true; $reboot = $true }
                259 { $noChange++ } # No matching device, or a better driver already exists.
                default { throw "PnPUtil failed for '$($inf.Name)': $($result.ExitCode). See Install-Drivers.txt." }
            }
            if ($null -ne $Logger) { & $Logger "PnPUtil $($inf.Name): $($result.ExitCode)." '1' }
        }
    }
    if ($null -ne $Logger) { & $Logger "Driver operation finished: changed=$changed, no-applicable/better-driver=$noChange, restart=$reboot. PnPUtil never forces a lower-ranked driver." '1' }
    [pscustomobject]@{ Changed = $changed; RebootRequired = $reboot; Planned = $false }
}

Export-ModuleMember -Function Get-OSDClientProperty, ConvertTo-OSDBIOSVersion, Get-OSDClientHardware, Get-OSDHPPlatformId, Get-OSDDellPlatformId, Assert-OSDClientLocalPath, Read-OSDClientManifest, Assert-OSDClientHPExecutable, ConvertTo-OSDClientArgument, Invoke-OSDClientProcess, New-OSDAdminPackageResource, Compare-OSDClientDriverVersion, Select-OSDLatestHPDriverPackage, Select-OSDLatestDellDriverPackage, Select-OSDLatestBIOSPackage, Read-OSDClientSafeXml, Resolve-OSDAdminServicePage, Invoke-OSDAdminServiceGet, Invoke-OSDDriverInstall, Assert-OSDClientAdministrator
