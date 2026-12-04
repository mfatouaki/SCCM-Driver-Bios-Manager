# Focused SMS Provider adapter. No legacy DAT globals, registry, UI or cloud APIs.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Common\OSDAutomation.Common.psm1') -ErrorAction Stop

function ConvertTo-OSDWqlLiteral {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if ($Value -match '[\x00-\x1f]') { throw 'Control characters are not allowed in WQL identifiers.' }
    # WQL escapes quotes and backslashes with a backslash (not SQL double quotes).
    return "'" + $Value.Replace('\', '\\').Replace("'", "\'") + "'"
}

function New-OSDConfigMgrContext {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$LogSession)
    $session = New-CimSession -ComputerName $Config.ConfigMgr.SiteServer -SessionOption (New-CimSessionOption -Protocol Dcom) -OperationTimeoutSec $Config.ConfigMgr.OperationTimeoutSeconds -ErrorAction Stop
    [pscustomobject]@{
        Config = $Config; Log = $LogSession; Session = $session
        Namespace = "root\SMS\Site_$($Config.ConfigMgr.SiteCode)"
        Targets = @(); Groups = @(); Deadline = $null
    }
}

function Close-OSDConfigMgrContext {
    param([Parameter(Mandatory)]$Context)
    # WhatIf applies to publication, not disposal of our read-only connection.
    if ($null -ne $Context.Session) { Remove-CimSession -CimSession $Context.Session -WhatIf:$false -ErrorAction Stop; $Context.Session = $null }
}

function Get-OSDCimTimeout {
    param([Parameter(Mandatory)]$Context)
    $seconds = $Context.Config.ConfigMgr.OperationTimeoutSeconds
    if ($null -ne $Context.Deadline) {
        $remaining = [int][Math]::Ceiling(($Context.Deadline - [DateTime]::UtcNow).TotalSeconds)
        if ($remaining -le 0) { throw 'ConfigMgr distribution deadline exceeded.' }
        $seconds = [Math]::Min($seconds, $remaining)
    }
    return $seconds
}

function Invoke-OSDCimQuery {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Query)
    if ($null -eq $Context.Session) { throw 'The ConfigMgr session is closed.' }
    try { Get-CimInstance -CimSession $Context.Session -Namespace $Context.Namespace -Query $Query -OperationTimeoutSec (Get-OSDCimTimeout $Context) -ErrorAction Stop }
    catch { throw "Scoped SMS Provider query failed on '$($Context.Config.ConfigMgr.SiteServer)': $($_.Exception.Message). No alternate account or broader query will be attempted." }
}

function New-OSDCimInstance {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$ClassName, [Parameter(Mandatory)][hashtable]$Property)
    New-CimInstance -CimSession $Context.Session -Namespace $Context.Namespace -ClassName $ClassName -Property $Property -OperationTimeoutSec (Get-OSDCimTimeout $Context) -ErrorAction Stop
}

function Set-OSDCimInstance {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$InputObject, [Parameter(Mandatory)][hashtable]$Property)
    Set-CimInstance -CimSession $Context.Session -InputObject $InputObject -Property $Property -OperationTimeoutSec (Get-OSDCimTimeout $Context) -ErrorAction Stop
}

function Remove-OSDCimInstance {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$InputObject)
    Remove-CimInstance -CimSession $Context.Session -InputObject $InputObject -OperationTimeoutSec (Get-OSDCimTimeout $Context) -Confirm:$false -ErrorAction Stop
}

function Invoke-OSDCimMethodBoundary {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][hashtable]$Arguments, $Instance, [string]$ClassName)
    $params = @{ CimSession = $Context.Session; MethodName = $Method; Arguments = $Arguments; OperationTimeoutSec = Get-OSDCimTimeout $Context; ErrorAction = 'Stop' }
    if ($null -ne $Instance) { $params.InputObject = $Instance } else { $params.Namespace = $Context.Namespace; $params.ClassName = $ClassName }
    Invoke-CimMethod @params
}

function Invoke-OSDCimMethod {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][hashtable]$Arguments, $Instance, [string]$ClassName)
    $result = Invoke-OSDCimMethodBoundary @PSBoundParameters
    if ($null -eq $result -or [uint32]$result.ReturnValue -ne 0) { throw "SMS Provider method '$Method' failed (ReturnValue: $(Get-OSDProperty $result ReturnValue 'missing'))." }
    return $result
}

function Resolve-OSDDistributionTargets {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context)
    $targets = @{}; $groups = @()
    foreach ($name in $Context.Config.ConfigMgr.DistributionPointGroups) {
        $rows = @(Invoke-OSDCimQuery $Context "SELECT * FROM SMS_DistributionPointGroup WHERE Name = $(ConvertTo-OSDWqlLiteral $name)")
        if ($rows.Count -ne 1) { throw "DP group '$name' was not uniquely found within this account's scope." }
        $group = $rows[0]
        if ([string]$group.GroupID -notmatch '^\{[A-Fa-f0-9-]{36}\}$') { throw "Invalid GroupID for '$name'." }
        $members = @(Invoke-OSDCimQuery $Context "SELECT DPNALPath FROM SMS_DPGroupMembers WHERE GroupID = $(ConvertTo-OSDWqlLiteral $group.GroupID)")
        if ($members.Count -eq 0) { throw "DP group '$name' has no accessible members." }
        foreach ($member in $members) {
            if ([string]::IsNullOrWhiteSpace([string]$member.DPNALPath)) { throw "A member of '$name' has no DPNALPath." }
            # Real SMS_DPGroupMembers schema: DPNALPath + GroupID, NOT DPID.
            # Resolve only this member. Never enumerate every DP in the site.
            $info = @(Invoke-OSDCimQuery $Context "SELECT ServerName, NALPath, SiteCode FROM SMS_DistributionPointInfo WHERE NALPath = $(ConvertTo-OSDWqlLiteral $member.DPNALPath)")
            if ($info.Count -ne 1 -or $info[0].NALPath -ine $member.DPNALPath) { throw "Cannot uniquely resolve a DP member in '$name'. No unfiltered fallback is permitted." }
            Assert-OSDDPIdentity $info[0]
            $targets[[string]$info[0].NALPath] = $info[0]
        }
        $groups += $group
    }
    foreach ($name in $Context.Config.ConfigMgr.DistributionPoints) {
        $rows = @(Invoke-OSDCimQuery $Context "SELECT ServerName, NALPath, SiteCode FROM SMS_DistributionPointInfo WHERE ServerName = $(ConvertTo-OSDWqlLiteral $name)")
        if ($rows.Count -ne 1 -or $rows[0].ServerName -ine $name) { throw "DP '$name' was not uniquely found within this account's scope." }
        Assert-OSDDPIdentity $rows[0]
        $targets[[string]$rows[0].NALPath] = $rows[0]
    }
    if ($targets.Count -eq 0) { throw 'No authorized distribution targets resolved.' }
    $Context.Groups = $groups; $Context.Targets = @($targets.Values | Sort-Object ServerName)
    foreach ($target in $Context.Targets) { Write-OSDLog $Context.Log "Distribution target: $($target.ServerName), owning site $($target.SiteCode)." }
    return $Context.Targets
}

function Assert-OSDDPIdentity {
    param([Parameter(Mandatory)]$Target)
    if ([string]$Target.ServerName -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]*$' -or [string]$Target.SiteCode -notmatch '^[A-Za-z0-9]{3}$' -or
        [string]$Target.NALPath -notmatch 'SMS_SITE=([A-Za-z0-9]{3})') { throw 'DP server, owning site code or NAL path is invalid.' }
    if ($Matches[1] -ine $Target.SiteCode) { throw 'DP SiteCode disagrees with its NAL path. A primary site code must not be substituted for a secondary site.' }
}

function Get-OSDPackageIdentity {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Model, [Parameter(Mandatory)]$TargetOS, [ValidateSet('Drivers', 'BIOS')][string]$Type)
    $allowed = @($Context.Config.Models | Where-Object { $_.OEM -eq $Model.OEM -and $_.Model -eq $Model.Model -and $_.Baseboards -eq $Model.Baseboards })
    if ($allowed.Count -ne 1 -or @($Context.Config.OS | Where-Object { $_.Label -eq $TargetOS.Label -and $_.Architecture -eq $TargetOS.Architecture }).Count -ne 1) { throw 'Package model or OS is outside the configured build scope.' }
    $name = if ($Type -eq 'BIOS') { "BIOS Update - $($Model.OEM) $($Model.Model)" } else { "Drivers - $($Model.OEM) $($Model.Model) - $($TargetOS.Label) $($TargetOS.Architecture)" }
    [pscustomobject]@{ Name = $name; OEM = $Model.OEM; Model = $Model.Model; Baseboards = $Model.Baseboards; PlatformIds = @($Model.PlatformIds); OS = $TargetOS; Type = $Type }
}

function Assert-OSDPackageScope {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity)
    if ($Identity.Type -notin @('Drivers', 'BIOS')) { throw 'Invalid package type.' }
    $models = @($Context.Config.Models | Where-Object { $_.OEM -eq $Identity.OEM -and $_.Model -eq $Identity.Model -and $_.Baseboards -eq $Identity.Baseboards })
    $oses = @($Context.Config.OS | Where-Object { $_.Label -eq $Identity.OS.Label -and $_.Architecture -eq $Identity.OS.Architecture })
    if ($models.Count -ne 1 -or $oses.Count -ne 1 -or
        (@($Identity.PlatformIds | Sort-Object -Unique) -join ',') -ine (@($models[0].PlatformIds | Sort-Object -Unique) -join ',')) { throw 'Package identity is outside the explicitly configured model/platform/OS scope.' }
    $expectedName = if ($Identity.Type -eq 'BIOS') { "BIOS Update - $($Identity.OEM) $($Identity.Model)" } else { "Drivers - $($Identity.OEM) $($Identity.Model) - $($Identity.OS.Label) $($Identity.OS.Architecture)" }
    if ($Identity.Name -cne $expectedName) { throw 'Package name is outside the configured identity scope.' }
}

function Get-OSDCimInstance {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$InputObject)
    Get-CimInstance -CimSession $Context.Session -InputObject $InputObject -OperationTimeoutSec (Get-OSDCimTimeout $Context) -ErrorAction Stop
}

function Get-OSDPackageDetails {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)]$Package)
    # Hydrate lazy SMS_Package properties by reading only the exact instance
    # already returned by the model/manufacturer-scoped query. No re-enumeration.
    if ($Package.Name -ne $Identity.Name -or $Package.Manufacturer -ne $Identity.OEM -or [string]$Package.PackageID -notmatch '^[A-Za-z0-9]{8}$') { throw 'The provider returned an out-of-scope package identity.' }
    $details = Get-OSDCimInstance $Context $Package
    if ($null -eq $details -or $details.PackageID -ne $Package.PackageID) { throw 'The exact package instance could not be read. No broader fallback is permitted.' }
    return $details
}

function Assert-OSDPackageMetadata {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)]$Package)
    if ($Package.Name -ne $Identity.Name -or $Package.Manufacturer -ne $Identity.OEM -or $Package.MIFName -ne $Identity.Model) { throw 'Package identity metadata does not match the configured model.' }
    if ([string]$Package.Description -notmatch 'Models included:\s*([A-Fa-f0-9,;\s]+)') { throw "Package '$($Package.PackageID)' has no recognized platform metadata; refusing to adopt it." }
    $boards = @($Matches[1].Trim() -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() } | Sort-Object -Unique)
    if (($boards -join ',') -ne (@($Identity.PlatformIds | Sort-Object -Unique) -join ',')) { throw "Package '$($Package.PackageID)' has a different platform scope." }
    if ($Identity.Type -eq 'Drivers' -and $Package.MIFVersion -ne "$($Identity.OS.Label) $($Identity.OS.Architecture)") { throw 'Driver package target OS metadata does not match.' }
    if (-not (Test-OSDChildPath ([string]$Package.PkgSourcePath) $Context.Config.PackagePath)) { throw "Package '$($Package.PackageID)' source is outside the configured PackagePath. Update the configuration or migrate the package explicitly." }
    ConvertTo-OSDVersionParts ([string]$Package.Version) | Out-Null
}

function Get-OSDExistingPackages {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity)
    Assert-OSDPackageScope $Context $Identity
    $query = "SELECT * FROM SMS_Package WHERE Name = $(ConvertTo-OSDWqlLiteral $Identity.Name) AND Manufacturer = $(ConvertTo-OSDWqlLiteral $Identity.OEM)"
    foreach ($package in @(Invoke-OSDCimQuery $Context $query)) {
        $details = Get-OSDPackageDetails $Context $Identity $package
        Assert-OSDPackageMetadata $Context $Identity $details
        $details
    }
}

function Get-OSDPackageUpdateDecision {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$CandidateVersion)
    ConvertTo-OSDVersionParts $CandidateVersion | Out-Null
    $latest = $null; $ties = @()
    foreach ($package in @(Get-OSDExistingPackages $Context $Identity)) {
        $comparison = if ($null -eq $latest) { 1 } else { Compare-OSDVersion $package.Version $latest.Version }
        if ($comparison -gt 0) { $latest = $package; $ties = @($package) }
        elseif ($comparison -eq 0) { $ties += $package }
    }
    if (@($ties | Select-Object -ExpandProperty PackageID -Unique).Count -gt 1) { throw "Duplicate latest-version packages for '$($Identity.Name)'. Resolve them explicitly before continuing." }
    $create = $null -eq $latest -or (Compare-OSDVersion $CandidateVersion $latest.Version) -gt 0
    [pscustomobject]@{ Create = $create; Existing = $latest; CandidateVersion = $CandidateVersion }
}

function Get-OSDScopedPackage {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID)
    Assert-OSDPackageScope $Context $Identity
    if ($PackageID -notmatch '^[A-Za-z0-9]{8}$') { throw 'Invalid PackageID.' }
    $rows = @(Invoke-OSDCimQuery $Context "SELECT * FROM SMS_Package WHERE PackageID = $(ConvertTo-OSDWqlLiteral $PackageID) AND Name = $(ConvertTo-OSDWqlLiteral $Identity.Name) AND Manufacturer = $(ConvertTo-OSDWqlLiteral $Identity.OEM)")
    if ($rows.Count -ne 1) { throw 'The package is not uniquely accessible within the configured scope.' }
    $details = Get-OSDPackageDetails $Context $Identity $rows[0]
    Assert-OSDPackageMetadata $Context $Identity $details
    return $details
}

function Resolve-OSDConsoleFolder {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity)
    Assert-OSDPackageScope $Context $Identity
    $folderID = $Context.Config.ConfigMgr.ConsoleFolderID
    if ($folderID -ge 0) {
        if ($folderID -eq 0) { return 0 }
        $rows = @(Invoke-OSDCimQuery $Context "SELECT * FROM SMS_ObjectContainerNode WHERE ContainerNodeID = $folderID AND ObjectType = 2")
        if ($rows.Count -ne 1) { throw "Configured package console folder ID '$folderID' is not accessible. No fallback folder will be chosen." }
        return $folderID
    }
    $path = [string](Get-OSDProperty $Context.Config.ConfigMgr.ConsoleFolders $Identity.Type '')
    $path = $path.Replace('{OEM}', $Identity.OEM)
    if ([string]::IsNullOrWhiteSpace($path)) { return 0 }
    $parent = 0
    foreach ($segment in @($path.Split('\'))) {
        if ([string]::IsNullOrWhiteSpace($segment) -or $segment -in @('.', '..')) { throw 'Invalid console folder path.' }
        $query = "SELECT * FROM SMS_ObjectContainerNode WHERE Name = $(ConvertTo-OSDWqlLiteral $segment) AND ObjectType = 2 AND ParentContainerNodeID = $parent"
        $rows = @(Invoke-OSDCimQuery $Context $query)
        if ($rows.Count -gt 1) { throw "Console folder '$segment' is ambiguous." }
        if ($rows.Count -eq 0) {
            if (-not $PSCmdlet.ShouldProcess($path, 'Create package console folder')) { return $null }
            New-OSDCimInstance $Context SMS_ObjectContainerNode @{ Name = $segment; ObjectType = [uint32]2; ParentContainerNodeID = [uint32]$parent } | Out-Null
            $rows = @(Invoke-OSDCimQuery $Context $query)
            if ($rows.Count -ne 1) { throw "New console folder '$segment' could not be verified." }
        }
        $parent = [int]$rows[0].ContainerNodeID
    }
    return $parent
}

function Get-OSDPackageSourcePath {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$Version)
    Assert-OSDPackageScope $Context $Identity
    ConvertTo-OSDVersionParts $Version | Out-Null
    $segments = @($Identity.OEM, $Identity.Model)
    if ($Identity.Type -eq 'BIOS') { $segments += 'BIOS' } else { $segments += @($Identity.OS.Label, $Identity.OS.Architecture) }
    $segments += $Version
    $destination = $Context.Config.PackagePath
    foreach ($segment in $segments) { $destination = Join-Path $destination (ConvertTo-OSDSafeSegment $segment) }
    if (-not (Test-OSDChildPath $destination $Context.Config.PackagePath)) { throw 'Unsafe package source destination.' }
    return [IO.Path]::GetFullPath($destination).TrimEnd('\')
}

function Publish-OSDConfigMgrPackage {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)]$Candidate, [Parameter(Mandatory)][string]$ContentPath)
    # Recheck immediately before writing. The build lock is shared by jobs on this installation.
    $decision = Get-OSDPackageUpdateDecision $Context $Identity $Candidate.Version
    if (-not $decision.Create) { return $decision.Existing }
    if (-not $PSCmdlet.ShouldProcess($Identity.Name, "Create immutable version $($Candidate.Version) and its ConfigMgr package")) { return }
    Assert-OSDNoReparsePoint $ContentPath -Recurse
    $destination = Get-OSDPackageSourcePath $Context $Identity $Candidate.Version
    $reuse = Test-Path -LiteralPath $destination
    $folderID = Resolve-OSDConsoleFolder $Context $Identity -Confirm:$false
    $parent = Split-Path -Parent $destination
    New-Item -Path $parent -ItemType Directory -Force -ErrorAction Stop | Out-Null
    Assert-OSDNoReparsePoint $parent
    $incoming = if ($reuse) { $destination } else { Join-Path $parent ('.incoming-' + [guid]::NewGuid().ToString('N')) }
    if (-not $reuse) {
        New-Item -Path $incoming -ItemType Directory -ErrorAction Stop | Out-Null
        Write-OSDLog $Context.Log "Copying immutable package content to '$incoming'."
        Copy-OSDContentTree $ContentPath $incoming
    }
    Assert-OSDNoReparsePoint $incoming -Recurse
    # Verify the published copy, including all drivers and firmware images.
    $sourceFiles = @(Get-OSDContentEntries $ContentPath | Where-Object { -not $_.IsDirectory })
    $copyFiles = @(Get-OSDContentEntries $incoming | Where-Object { -not $_.IsDirectory })
    if ($sourceFiles.Count -ne $copyFiles.Count) { throw 'Content folder file count differs from the staged version; nothing was overwritten.' }
    $heartbeat = [DateTime]::UtcNow; $checked = 0
    foreach ($file in $sourceFiles) {
        $relative = $file.FullName.Substring($ContentPath.TrimEnd('\').Length + 1)
        if ((Get-OSDFileSHA256 $file.FullName) -ne (Get-OSDFileSHA256 ($incoming.TrimEnd('\') + '\' + $relative))) { throw "Content copy validation failed for '$relative'. Content was retained and not overwritten." }
        $checked++
        if (([DateTime]::UtcNow - $heartbeat).TotalSeconds -ge 30) { Write-OSDLog $Context.Log "Publication integrity: $checked/$($sourceFiles.Count) files verified."; $heartbeat = [DateTime]::UtcNow }
    }
    if ($reuse) { Write-OSDLog $Context.Log 'Resuming an interrupted publication: existing content is byte-identical, including its manifest; no overwrite.' Warning }
    else { [IO.Directory]::Move((ConvertTo-OSDExtendedPath $incoming), (ConvertTo-OSDExtendedPath $destination)) }
    $description = "Models included: $($Identity.Baseboards)"
    if ($Identity.Type -eq 'BIOS') {
        $date = ([DateTime]::Parse($Candidate.ReleaseDate, [Globalization.CultureInfo]::InvariantCulture)).ToString('yyyyMMdd')
        $description = "(Models included:$($Identity.Baseboards)) (Release Date:$date)"
    }
    $priority = switch ($Context.Config.ConfigMgr.DistributionPriority) { 'High' { 1 }; 'Low' { 3 }; default { 2 } }
    $properties = @{
        Name = [string]$Identity.Name; Manufacturer = [string]$Identity.OEM; Version = [string]$Candidate.Version
        MIFName = [string]$Identity.Model; MIFVersion = if ($Identity.Type -eq 'BIOS') { '' } else { "$($Identity.OS.Label) $($Identity.OS.Architecture)" }
        PkgSourcePath = $destination; PkgSourceFlag = [uint32]2; Priority = [uint32]$priority; Description = $description
    }
    $created = New-OSDCimInstance $Context SMS_Package $properties
    if ([string]$created.PackageID -notmatch '^[A-Za-z0-9]{8}$') { throw "SMS Provider did not return a valid package ID. Content remains at '$destination'; no success was reported." }
    $package = Get-OSDScopedPackage $Context $Identity ([string]$created.PackageID)
    Write-OSDLog $Context.Log "Created $($package.PackageID): $($Identity.Name), version $($Candidate.Version)."
    Set-OSDPackageConsoleFolder $Context $Identity $package.PackageID $folderID -Confirm:$false
    return $package
}

function Set-OSDPackageConsoleFolder {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID, [Parameter(Mandatory)][int]$FolderID)
    Get-OSDScopedPackage $Context $Identity $PackageID | Out-Null
    if ($FolderID -eq 0) { return }
    $folder = @(Invoke-OSDCimQuery $Context "SELECT ContainerNodeID FROM SMS_ObjectContainerNode WHERE ContainerNodeID = $FolderID AND ObjectType = 2")
    if ($folder.Count -ne 1) { throw 'Target console folder is no longer accessible.' }
    $rows = @(Invoke-OSDCimQuery $Context "SELECT ContainerNodeID FROM SMS_ObjectContainerItem WHERE InstanceKey = $(ConvertTo-OSDWqlLiteral $PackageID) AND ObjectType = 2")
    if ($rows.Count -gt 1) { throw 'Package has ambiguous console folder membership.' }
    $current = if ($rows.Count -eq 0) { 0 } else { [int]$rows[0].ContainerNodeID }
    if ($current -ne $FolderID -and $PSCmdlet.ShouldProcess($PackageID, "Move to package console folder $FolderID")) {
        $previousDeadline = $Context.Deadline
        $limit = [DateTime]::UtcNow.AddSeconds($Context.Config.ConfigMgr.OperationTimeoutSeconds)
        if ($null -ne $previousDeadline -and $previousDeadline -lt $limit) { $limit = $previousDeadline }
        $Context.Deadline = $limit
        try {
            Invoke-OSDCimMethod $Context -ClassName SMS_ObjectContainerItem -Method MoveMembers -Arguments @{ InstanceKeys = [string[]]@($PackageID); ContainerNodeID = [uint32]$current; TargetContainerNodeID = [uint32]$FolderID; ObjectType = [uint32]2 } | Out-Null
            while ([DateTime]::UtcNow -lt $Context.Deadline) {
                $membership = @(Invoke-OSDCimQuery $Context "SELECT ContainerNodeID FROM SMS_ObjectContainerItem WHERE InstanceKey = $(ConvertTo-OSDWqlLiteral $PackageID) AND ObjectType = 2")
                if ($membership.Count -gt 1) { throw 'Ambiguous package folder membership after MoveMembers.' }
                if ($membership.Count -eq 1 -and [int]$membership[0].ContainerNodeID -eq $FolderID) { Write-OSDLog $Context.Log "$PackageID console folder confirmed: $FolderID."; return }
                $remaining = ($Context.Deadline - [DateTime]::UtcNow).TotalSeconds
                if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int]([Math]::Min(1, $remaining) * 1000)) }
            }
            throw "Package $PackageID folder move was not confirmed before the deadline. Re-run to reconcile; no fallback folder was selected."
        } finally { $Context.Deadline = $previousDeadline }
    }
}

function Get-OSDDistributionSnapshot {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID)
    $package = Get-OSDScopedPackage $Context $Identity $PackageID
    $rows = @()
    foreach ($target in $Context.Targets) {
        $rows += @(Invoke-OSDCimQuery $Context "SELECT ServerNALPath, State, SourceVersion FROM SMS_PackageStatusDistPointsSummarizer WHERE PackageID = $(ConvertTo-OSDWqlLiteral $PackageID) AND ServerNALPath = $(ConvertTo-OSDWqlLiteral $target.NALPath)")
    }
    [pscustomobject]@{ SourceVersion = [int]$package.SourceVersion; Rows = $rows }
}

function Test-OSDDistributionComplete {
    param([Parameter(Mandatory)]$Snapshot, [Parameter(Mandatory)]$Target)
    return @($Snapshot.Rows | Where-Object { $_.ServerNALPath -ieq $Target.NALPath -and [int]$_.State -eq 0 -and [int]$_.SourceVersion -eq $Snapshot.SourceVersion -and $Snapshot.SourceVersion -gt 0 }).Count -eq 1
}

function Get-OSDGroupAssignments {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID)
    Assert-OSDPackageScope $Context $Identity
    foreach ($group in $Context.Groups) {
        if ($Context.Config.ConfigMgr.DistributionPointGroups -notcontains $group.Name) { throw 'Distribution group is outside the configured scope.' }
        $scoped = @(Invoke-OSDCimQuery $Context "SELECT * FROM SMS_DistributionPointGroup WHERE GroupID = $(ConvertTo-OSDWqlLiteral $group.GroupID) AND Name = $(ConvertTo-OSDWqlLiteral $group.Name)")
        if ($scoped.Count -ne 1) { throw 'Configured distribution group is no longer accessible.' }
        $rows = @(Invoke-OSDCimQuery $Context "SELECT GroupID, PkgID FROM SMS_DPGroupPackages WHERE GroupID = $(ConvertTo-OSDWqlLiteral $group.GroupID) AND PkgID = $(ConvertTo-OSDWqlLiteral $PackageID)")
        if ($rows.Count -gt 1) { throw 'Ambiguous distribution group/package association.' }
        [pscustomobject]@{ Group = $scoped[0]; Assigned = $rows.Count -eq 1 }
    }
}

function Sync-OSDConfigMgrDistribution {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID)
    if ($Context.Targets.Count -eq 0) { throw 'Resolve configured distribution targets before distributing a package.' }
    $snapshot = Get-OSDDistributionSnapshot $Context $Identity $PackageID
    $pending = @($Context.Targets | Where-Object { -not (Test-OSDDistributionComplete $snapshot $_) })
    $groupsPending = @(Get-OSDGroupAssignments $Context $Identity $PackageID | Where-Object { -not $_.Assigned })
    if ($pending.Count -eq 0 -and $groupsPending.Count -eq 0) { Write-OSDLog $Context.Log "$PackageID is confirmed on all $($Context.Targets.Count) configured DPs and groups at source version $($snapshot.SourceVersion)."; return $true }
    if (-not $PSCmdlet.ShouldProcess($PackageID, "Reconcile $($pending.Count) configured DP(s) and $($groupsPending.Count) group association(s)")) { return $false }
    $Context.Deadline = [DateTime]::UtcNow.AddMinutes($Context.Config.ConfigMgr.DistributionTimeoutMinutes)
    try {
        $package = Get-OSDScopedPackage $Context $Identity $PackageID
        # Assign the package to the group itself, so future group members inherit it.
        foreach ($association in $groupsPending) {
            Invoke-OSDCimMethod $Context -Instance $association.Group -Method AddPackages -Arguments @{ PackageIDs = [string[]]@($PackageID) } | Out-Null
        }
        foreach ($target in $pending) {
            $assigned = @(Invoke-OSDCimQuery $Context "SELECT * FROM SMS_DistributionPoint WHERE PackageID = $(ConvertTo-OSDWqlLiteral $PackageID) AND ServerNALPath = $(ConvertTo-OSDWqlLiteral $target.NALPath)")
            if ($assigned.Count -gt 1) { throw 'Ambiguous DP assignment; refusing to alter it.' }
            if ($assigned.Count -eq 0) {
                New-OSDCimInstance $Context SMS_DistributionPoint @{ PackageID = $PackageID; ServerNALPath = [string]$target.NALPath; SiteCode = [string]$target.SiteCode } | Out-Null
            } else {
                $active = @($snapshot.Rows | Where-Object { $_.ServerNALPath -ieq $target.NALPath -and [int]$_.State -in @(1, 2) -and [int]$_.SourceVersion -eq $snapshot.SourceVersion })
                # 0 installed, 1 pending, 2 retrying, 3 failed. Do not restart active transfers.
                if ($active.Count -eq 0) { Set-OSDCimInstance $Context $assigned[0] @{ RefreshNow = $true } | Out-Null }
            }
        }
        if (-not $Context.Config.PackageRetention.Enabled) {
            Write-OSDLog $Context.Log "$PackageID : distribution request processed by SCCM. Transfer completion not verified."
            return $true
        }
        $last = ''
        while ([DateTime]::UtcNow -lt $Context.Deadline) {
            $snapshot = Get-OSDDistributionSnapshot $Context $Identity $PackageID
            $pending = @($Context.Targets | Where-Object { -not (Test-OSDDistributionComplete $snapshot $_) })
            $groupsPending = @(Get-OSDGroupAssignments $Context $Identity $PackageID | Where-Object { -not $_.Assigned })
            $detail = @($pending | ForEach-Object {
                $target = $_; $row = @($snapshot.Rows | Where-Object { $_.ServerNALPath -ieq $target.NALPath })
                if ($row.Count -eq 1) { "$($target.ServerName): state=$($row[0].State), source=$($row[0].SourceVersion)/$($snapshot.SourceVersion)" } else { "$($target.ServerName): status missing/ambiguous" }
            }) -join '; '
            if ($pending.Count -eq 0 -and $groupsPending.Count -eq 0) { Write-OSDLog $Context.Log "$PackageID distribution confirmed on all configured DPs and groups (source version $($snapshot.SourceVersion))."; return $true }
            if ($groupsPending.Count -gt 0) { $detail += "; group association pending: $($groupsPending.Count)" }
            # Heartbeat remains visible even while external state is unchanged.
            Write-OSDLog $Context.Log "$PackageID distribution pending: $detail"
            $last = $detail
            $remaining = ($Context.Deadline - [DateTime]::UtcNow).TotalSeconds
            if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int]([Math]::Min($remaining, $Context.Config.ConfigMgr.PollSeconds) * 1000)) }
        }
        throw "Distribution of $PackageID not confirmed within $($Context.Config.ConfigMgr.DistributionTimeoutMinutes) minute(s): $last. Re-run to verify/retry the existing package, without rebuilding."
    } finally { $Context.Deadline = $null }
}

function Remove-OSDRetiredSource {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)]$Package)
    $expected = Get-OSDPackageSourcePath $Context $Identity $Package.Version
    $source = [IO.Path]::GetFullPath([string]$Package.PkgSourcePath).TrimEnd('\')
    if ($source -ine $expected -or -not (Test-OSDChildPath $source $Context.Config.PackagePath)) { throw 'Refusing to remove a source outside its exact model/type/OS/version folder.' }
    # Never edit the SCCM content library. Only the original versioned source folder.
    $users = @(Invoke-OSDCimQuery $Context "SELECT PackageID FROM SMS_Package WHERE PkgSourcePath = $(ConvertTo-OSDWqlLiteral $source)")
    if ($users.Count -gt 0) { throw 'The retired source is still referenced by an accessible SCCM package; source retained.' }
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { return 'AlreadyAbsent' }
    Assert-OSDNoReparsePoint $source -Recurse
    Remove-Item -LiteralPath $source -Recurse -Force -ErrorAction Stop
    if (Test-Path -LiteralPath $source) { throw 'The retired source folder removal could not be confirmed.' }
    return 'Deleted'
}

function Invoke-OSDPackageRetention {
    <# RetainCount = number of PREVIOUS versions to keep, not total versions.
       Call only after Sync-OSDConfigMgrDistribution succeeded. The latest
       version is rechecked here, even during a retry or a standalone call.
       Explicit TS references are protected. Dynamically selected packages in
       running TSs are not represented by this class: schedule outside OSD runs. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Identity, [Parameter(Mandatory)][string]$PackageID)
    $settings = Get-OSDProperty $Context.Config PackageRetention
    $enabled = Get-OSDProperty $settings Enabled $false
    if ($enabled -isnot [bool]) { throw 'Retention.Enabled must be a boolean.' }
    if (-not $enabled) { return }
    $retainCount = Get-OSDProperty $settings RetainCount 0
    if (($retainCount -isnot [int] -and $retainCount -isnot [long]) -or $retainCount -lt 0 -or $retainCount -gt 100) { throw 'Invalid package retention count.' }
    $deleteSources = Get-OSDProperty $settings DeleteSourceFolderOnRemoval $false
    if ($deleteSources -isnot [bool]) { throw 'Retention.DeleteSourceFolderOnRemoval must be a boolean.' }
    $packages = @(Get-OSDExistingPackages $Context $Identity)
    $current = @($packages | Where-Object PackageID -eq $PackageID)
    if ($current.Count -ne 1) { throw 'Retention requires the exact current package within the configured identity.' }
    $current = $current[0]
    if (@($packages | Where-Object { $_.PackageID -ne $PackageID -and (Compare-OSDVersion $_.Version $current.Version) -ge 0 }).Count -gt 0) { throw 'Retention target is not the unique latest version; nothing was deleted.' }
    if ($Context.Targets.Count -eq 0) { throw 'Retention requires resolved distribution targets.' }
    $snapshot = Get-OSDDistributionSnapshot $Context $Identity $PackageID
    if (@($Context.Targets | Where-Object { -not (Test-OSDDistributionComplete $snapshot $_) }).Count -gt 0 -or
        @(Get-OSDGroupAssignments $Context $Identity $PackageID | Where-Object { -not $_.Assigned }).Count -gt 0) { throw 'The latest package distribution is not confirmed; old versions were retained.' }
    # Sort by the same numeric/OEM-aware comparator used for discovery, not text or SourceDate.
    $older = @($packages | Where-Object PackageID -ne $PackageID)
    for ($i = 0; $i -lt $older.Count; $i++) {
        for ($j = $i + 1; $j -lt $older.Count; $j++) {
            if ((Compare-OSDVersion $older[$j].Version $older[$i].Version) -gt 0) { $temp = $older[$i]; $older[$i] = $older[$j]; $older[$j] = $temp }
        }
    }
    # Keep all package objects tied at the retention boundary rather than choosing an arbitrary one.
    $keepVersions = @()
    foreach ($old in $older) {
        if (@($keepVersions | Where-Object { (Compare-OSDVersion $_ $old.Version) -eq 0 }).Count -eq 0 -and $keepVersions.Count -lt $retainCount) { $keepVersions += $old.Version }
    }
    foreach ($old in $older) {
        if (@($keepVersions | Where-Object { (Compare-OSDVersion $_ $old.Version) -eq 0 }).Count -gt 0) { continue }
        $result = [ordered]@{ PackageID = $old.PackageID; Version = $old.Version; SourcePath = $old.PkgSourcePath; Action = 'Failed'; SourceAction = 'Retained'; Error = $null }
        try {
            $plannedVersion = [string]$old.Version
            $plannedSource = [IO.Path]::GetFullPath([string]$old.PkgSourcePath).TrimEnd('\')
            $old = Get-OSDScopedPackage $Context $Identity $old.PackageID
            if ((Compare-OSDVersion $old.Version $plannedVersion) -ne 0 -or
                [IO.Path]::GetFullPath([string]$old.PkgSourcePath).TrimEnd('\') -ine $plannedSource -or
                (Compare-OSDVersion $old.Version $current.Version) -ge 0) { throw 'The old package changed version or source during retention.' }
            # A same-name package must never allow deletion of a parent, sibling,
            # source outside PackagePath, or source shared with a retained version.
            $source = [IO.Path]::GetFullPath([string]$old.PkgSourcePath).TrimEnd('\')
            if ($deleteSources) {
                $expected = Get-OSDPackageSourcePath $Context $Identity $old.Version
                if ($source -ine $expected -or -not (Test-OSDChildPath $source $Context.Config.PackagePath)) { throw 'Old source is not its exact version folder; no package or files were deleted.' }
                if (Test-Path -LiteralPath $source -PathType Container) { Assert-OSDNoReparsePoint $source -Recurse }
                foreach ($other in $packages | Where-Object PackageID -ne $old.PackageID) {
                    $otherSource = [IO.Path]::GetFullPath([string]$other.PkgSourcePath).TrimEnd('\')
                    if ($source -ieq $otherSource -or (Test-OSDChildPath $otherSource $source) -or (Test-OSDChildPath $source $otherSource)) { throw 'Old source overlaps another package source; nothing was deleted.' }
                }
                $shared = @(Invoke-OSDCimQuery $Context "SELECT PackageID FROM SMS_Package WHERE PkgSourcePath = $(ConvertTo-OSDWqlLiteral $source)")
                if (@($shared | Where-Object PackageID -ne $old.PackageID).Count -gt 0) { throw 'Old source is shared with another package; nothing was deleted.' }
            }
            $references = @(Invoke-OSDCimQuery $Context "SELECT PackageID FROM SMS_TaskSequenceReferencesInfo WHERE ReferencePackageID = $(ConvertTo-OSDWqlLiteral $old.PackageID)")
            if ($references.Count -gt 0) {
                $result.Action = 'SkippedReferenced'
                Write-OSDLog $Context.Log "Retention: $($old.PackageID) is explicitly referenced by a TS; package and source retained." Warning
            } elseif ($PSCmdlet.ShouldProcess("$($old.PackageID), $($old.Version), $source", 'Remove superseded SCCM package and optionally its versioned source')) {
                Write-OSDLog $Context.Log "Retention: removing $($old.PackageID), version $($old.Version)."
                Remove-OSDCimInstance $Context $old
                $query = "SELECT PackageID FROM SMS_Package WHERE PackageID = $(ConvertTo-OSDWqlLiteral $old.PackageID)"
                $deadline = [DateTime]::UtcNow.AddSeconds($Context.Config.ConfigMgr.OperationTimeoutSeconds)
                while (@(Invoke-OSDCimQuery $Context $query).Count -gt 0) {
                    if ([DateTime]::UtcNow -ge $deadline) { throw 'SCCM package deletion was not confirmed; source retained.' }
                    Start-Sleep -Milliseconds 250
                }
                $result.Action = 'Deleted'
                if ($deleteSources) { $result.SourceAction = Remove-OSDRetiredSource $Context $Identity $old }
                Write-OSDLog $Context.Log "Retention: $($old.PackageID) removed; source=$($result.SourceAction)."
            } else { $result.Action = if ($WhatIfPreference) { 'WouldDelete' } else { 'Declined' } }
        } catch {
            $result.Action = if ($result.Action -eq 'Deleted') { 'SourceCleanupFailed' } else { 'Failed' }
            $result.Error = $_.Exception.Message
            Write-OSDLog $Context.Log "Retention: $($old.PackageID): $($result.Error)" Error
        }
        [pscustomobject]$result
    }
}

Export-ModuleMember -Function New-OSDConfigMgrContext, Close-OSDConfigMgrContext, Resolve-OSDDistributionTargets, Get-OSDPackageIdentity, Get-OSDPackageUpdateDecision, Publish-OSDConfigMgrPackage, Sync-OSDConfigMgrDistribution, Resolve-OSDConsoleFolder, Set-OSDPackageConsoleFolder, Invoke-OSDPackageRetention
