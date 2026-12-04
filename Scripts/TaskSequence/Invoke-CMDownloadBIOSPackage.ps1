<#
.SYNOPSIS
	Download BIOS package (regular package) matching computer model and manufacturer.
	
.DESCRIPTION
    This script will determine the model of the computer and manufacturer and then query the specified endpoint
    for ConfigMgr WebService for a list of Packages. It then sets the OSDDownloadDownloadPackages variable to include
    the PackageID property of a package matching the computer model. If multiple packages are detect, it will select
	most current one by the creation date of the packages.

.PARAMETER BareMetal
	Set the script to operate in 'BareMetal' (WinPE) deployment type mode.

.PARAMETER BIOSUpdate
	Set the script to operate in 'BIOSUpdate' (full OS) deployment type mode.

.PARAMETER XMLPackage
	Set the script to operate in 'XMLPackage' deployment type mode, where BIOS package details are read from a pre-downloaded DriverPackages.xml logic file instead of the AdminService.

.PARAMETER XMLDeploymentType
	Specify the deployment type mode for XML based BIOS package deployments, e.g. 'BareMetal' or 'BIOSUpdate'.

.PARAMETER DebugMode
	Set the script to operate in 'DebugMode' deployment type mode.

.PARAMETER Endpoint
	Specify the internal fully qualified domain name of the server hosting the AdminService, e.g. CM01.domain.local.

.PARAMETER UserName
	Specify the service account user name used for authenticating against the AdminService endpoint.

.PARAMETER Password
	Specify the service account password used for authenticating against the AdminService endpoint.
	
.PARAMETER Filter
	Define a filter used when calling ConfigMgr WebService to only return objects matching the filter.

.PARAMETER OperationalMode
	Define the operational mode, either Production or Pilot, for when calling ConfigMgr WebService to only return objects matching the selected operational mode.

.PARAMETER Manufacturer
	Override the automatically detected computer manufacturer when running in debug mode.

.PARAMETER ComputerModel
	Override the automatically detected computer model when running in debug mode.

.PARAMETER SystemSKU
	Override the automatically detected SystemSKU when running in debug mode.

.PARAMETER ForceDownload
	Force the matching BIOS package to be downloaded (and flagged for flashing) even when the installed BIOS version already matches the package version. This is an opt-in switch used for intentional re-application scenarios -- for example recreating Dell BIOS recovery images on newer Pro/Precision platforms after OS deployment, SSD replacement or disk wipes. The equivalent task sequence variable is SMSTSForceBIOSDownload=True. Default behaviour (skip when already up to date) is unchanged.

.PARAMETER OSVersionFallback
	Use this switch to check for drivers packages that matches earlier versions of Windows than what's specified as input for TargetOSVersion.

.EXAMPLE
	# Detect and download latest available BIOS package with ConfigMgr through the admin service in a baremetal deployment (default):
	.\Invoke-CMDownloadBIOSPackage.ps1 -BareMetal -Endpoint "CM01.domain.com" 

	# Detect and download latest available BIOS package with ConfigMgr through the admin service in a full OS deployment:
	.\Invoke-CMDownloadBIOSPackage.ps1 -BIOSUpdate -Endpoint "CM01.domain.com"

	# Detect and download latest available BIOS package using a pre-downloaded XML package logic file in a baremetal deployment:
	.\Invoke-CMDownloadBIOSPackage.ps1 -XMLPackage -XMLDeploymentType "BareMetal"

	# Detect and download latest available BIOS package using a pre-downloaded XML package logic file in a full OS deployment:
	.\Invoke-CMDownloadBIOSPackage.ps1 -XMLPackage -XMLDeploymentType "BIOSUpdate"

	# Detect, and report on the matched BIOS release without downloading / in full OS
	.\Invoke-CMDownloadBIOSPackage.ps1 -Endpoint "CM01.domain.com" -UserName "Username" -Password "Password" -DebugMode
	
	# Detect, and report on the matched BIOS release without downloading / in full OS, with the make / model / sku specified
	.\Invoke-CMDownloadBIOSPackage.ps1 -Endpoint "CM01.domain.com" -UserName "Username" -Password "Password" -Manufacturer "HP" -ComptuerModel "ZBook Studio x360 G5" -SystemSKU "8427" -DebugMode

.NOTES
    FileName:    Invoke-CMDownloadBIOSPackage.ps1
	Author:      Nickolaj Andersen / Maurice Daly
    Contact:     @NickolajA / @MoDaly_IT
    Created:     2020-10-30
    Updated:     2026-09-03

    Version history:
    3.0.0 - (2020-10-30) - Script created
	3.0.1 - (2020-12-04) - Fixes to parameter sets, matching logic and removal of no longer code
						 - Added TS variable support for Resource URL
	3.0.2 - (2020-12-09) - Added new functionality to be able to read a custom Application ID URI, if the default of https://ConfigMgrService is not defined on the ServerApp.
	3.0.3 - (2020-12-10) - Fixed issue in WinPE, with addition of baremetal parameter switch (now default)
						   Added BIOSUpdate parameter switch for Full OS deployments
	3.0.4 - (2026-08-05) - Multiple-package selection hardening and fixes:
						 - Fixed Lenovo model-name fallback that re-sorted an already-nulled package list, causing valid model-type matches to be discarded and the run to bail out (exit 1).
						 - Unified the "latest package" sort key to SourceDate for HP and Microsoft (previously PackageCreated, which is not a property on the AdminService SMS_Package object, so the list was left unsorted and an older package could be selected).
						 - Tightened SystemSKU matching to compare whole alphanumeric tokens instead of using -match (regex substring), preventing spurious multi-package matches where a short SKU matched inside another SKU or elsewhere in the description.
						 - Normalised the reduced package list to an array so .Count and index access behave predictably after Select-Object -First 1.
						 - Corrected $null comparisons to place $null on the left-hand side.
						 - Added a documented placeholder (default) branch in Get-ComputerData describing how to add support for custom/unlisted manufacturers.
						 - Logging improvements for troubleshooting: Invoke-Executable launch failures are now written to the log file (Severity 3) instead of only Write-Warning, and return -1 rather than silently continuing; Get-ComputerData wraps manufacturer detection in try/catch that logs the manufacturer context on failure and degrades gracefully; and a script version + key parameter banner is written at startup.
	3.0.5 - (2026-08-21) - Fixed BIOS package detection failing in a live task sequence while succeeding in DebugMode (#902):
					 - Get-BIOSUpdate matched packages against the script-level $ComputerModel parameter, which is only populated in DebugMode. In a real (BareMetal/BIOSUpdate) run it was empty, so the ComputerModel detection method and the SystemSKU-to-model fallback compared against a blank string and never matched -- most visible on Lenovo, where the SystemSKU is only the 4-char machine type and the model-name fallback is often required. Now uses $ComputerSystemType (the detected/overridden $InputObject.Model) so matching behaves identically in both modes.
	3.0.6 - (2026-08-31) - Added optional force-download support for intentional BIOS re-application (MSEndpointMgr/ModernBIOSManagement#31):
					 - New -ForceDownload switch (and SMSTSForceBIOSDownload=True task sequence variable) downloads the matching BIOS package and flags it for flashing (NewBIOSAvailable=true) even when the installed version already matches the package version. Enables recreating Dell BIOS recovery images (stored on internal NVMe) after OSD, SSD replacement or disk wipes. Opt-in only; default behaviour (skip when already up to date) is unchanged. Note: forcing the flash of the same version on Dell also requires the companion Dell BIOS update step to pass Dell's /f switch.
	3.0.7 - (2026-09-03) - Added the missing XMLPackage parameter set (MSEndpointMgr/ModernBIOSManagement#32):
					 - The script body already implemented XML (non-AdminService) package logic -- Get-DeploymentType, Get-BIOSPackages and the AdminService phase all branch on the 'XMLPackage' parameter set name -- but the parameter set itself was never declared in the param block. Running the script with -XMLPackage therefore failed at parameter binding ("A parameter cannot be found that matches parameter name 'XMLPackage'"), making XML/standalone (webservice-less) BIOS deployments impossible. Added the -XMLPackage switch and -XMLDeploymentType parameter (BareMetal/BIOSUpdate), and extended -Filter, -OperationalMode and -ForceDownload to the XMLPackage parameter set.
					 - Fixed the "latest package by creation date" selection sorting SourceDate as text rather than as a date. Packages read from the XML logic file always carry SourceDate as a string, so Sort-Object compared text and, with a culture formatted stamp ('03/09/2026 12:00:00'), an older BIOS package could be selected whenever multiple packages matched a device. New ConvertTo-PackageSourceDate helper normalises ISO 8601, WMI DMTF, culture formatted and DateTime values to a sortable [datetime] (unparsable values sort last), and all five Dell/Lenovo/HP/Microsoft selection sorts now use it.
	3.0.8 - (2026-09-03) - Added AdminService authentication resiliency for the ConfigMgr 2603 security changes:
					 - ConfigMgr 2603 rejects AdminService authentication that uses a bare service account user name (e.g. 'svc-osd'), a configuration that worked on earlier builds, so existing task sequences began failing with 401 Unauthorized. Get-AuthCredential now warns when the configured user name is not in UPN format and recommends updating it, naming the alternative formats that will be attempted.
					 - Get-AuthDomainName resolves the Active Directory DNS domain from, in order: the OSDDOMAINNAME / OSDJoinDomainName task sequence variables, the domain membership of the running device (full OS only), and the DNS suffix of the AdminService endpoint or management point host name (the only sources available in WinPE).
					 - Get-AdminServiceItem now retries the request with the UPN form (user@domain.com) and then the down-level form (DOMAIN\user) when, and only when, the AdminService responds with 401 Unauthorized. The configured value is always attempted first so a working environment is unchanged, the working credential is reused for the remainder of the run, and a run where every format is rejected logs explicit guidance to move the account to UPN format.
					 - The self-signed certificate callback was moved into Set-CertificateValidationCallback and is now only registered once per run. Previously Add-Type ran on every certificate failure, so a second AdminService call hitting the same condition failed with a duplicate type error.
	3.0.9 - (2026-09-21) - Security: removed the blanket TLS certificate validation bypass from the AdminService connection path:
					 - Set-CertificateValidationCallback installed a callback that returned true for every certificate presented by any host, for the remainder of the process, and the service account credential was then sent over that connection. Any machine able to answer for the endpoint address (DNS, DHCP or ARP spoofing on the deployment network) could therefore collect the AdminService service account password. That callback and its base64 encoded type definition have been removed.
					 - Set-PinnedCertificateValidationCallback replaces it. A certificate that does not chain to a trusted root is now accepted only when its SHA1 thumbprint matches the value supplied through the 'MDMCertificateThumbprint' task sequence variable or the new CertificateThumbprint parameter. Every other validation failure remains a failure, and a certificate that already validates normally is unaffected.
					 - When no thumbprint is configured the request is not retried and the credential is not sent. The log names both remedies: trust the issuing CA on the machine (import the root certificate into the boot image for WinPE), or configure the expected thumbprint. BREAKING: an environment that relied on the old bypass to reach a self-signed AdminService binding must do one of those two before this version will connect.

#>
[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = "BareMetal")]
param (
	[parameter(Mandatory = $true, ParameterSetName = "BareMetal", HelpMessage = "Set the script to operate in 'BareMetal' deployment type mode.")]
	[switch]$BareMetal,
	
	[parameter(Mandatory = $true, ParameterSetName = "BIOSUpdate", HelpMessage = "Set the script to operate in 'BIOSUpdate' deployment type mode.")]
	[switch]$BIOSUpdate,

	[parameter(Mandatory = $true, ParameterSetName = "XMLPackage", HelpMessage = "Set the script to operate in 'XMLPackage' deployment type mode.")]
	[switch]$XMLPackage,

	[parameter(Mandatory = $true, ParameterSetName = "BIOSUpdate", HelpMessage = "Specify the internal fully qualified domain name of the server hosting the AdminService, e.g. CM01.domain.local.")]
	[parameter(Mandatory = $true, ParameterSetName = "BareMetal")]
	[parameter(Mandatory = $true, ParameterSetName = "Debug")]
	[ValidateNotNullOrEmpty()]
	[string]$Endpoint,

	[parameter(Mandatory = $false, ParameterSetName = "XMLPackage", HelpMessage = "Specify the deployment type mode for XML based BIOS package deployments, e.g. 'BareMetal' or 'BIOSUpdate'.")]
	[ValidateNotNullOrEmpty()]
	[ValidateSet("BareMetal", "BIOSUpdate")]
	[string]$XMLDeploymentType = "BareMetal",

	[parameter(Mandatory = $false, ParameterSetName = "Debug", HelpMessage = "Set the script to operate in 'DebugMode' deployment type mode.")]
	[switch]$DebugMode,
	
	[parameter(Mandatory = $true, ParameterSetName = "Debug", HelpMessage = "Specify the service account user name used for authenticating against the AdminService endpoint.")]
	[ValidateNotNullOrEmpty()]
	[string]$UserName = "",
	
	[parameter(Mandatory = $true, ParameterSetName = "Debug", HelpMessage = "Specify the service account password used for authenticating against the AdminService endpoint.")]
	[ValidateNotNullOrEmpty()]
	[string]$Password = "",
	
	[parameter(Mandatory = $false, HelpMessage = "Specify the expected SHA1 thumbprint of the AdminService certificate. Only required when that certificate does not chain to a root this machine trusts, such as a ConfigMgr self-signed binding.")]
	[AllowEmptyString()]
	[string]$CertificateThumbprint = "",
	
	[parameter(Mandatory = $false, ParameterSetName = "BIOSUpdate", HelpMessage = "Define a filter used when calling the AdminService to only return objects matching the filter.")]
	[parameter(Mandatory = $false, ParameterSetName = "BareMetal")]
	[parameter(Mandatory = $false, ParameterSetName = "XMLPackage")]
	[ValidateNotNullOrEmpty()]
	[string]$Filter = "BIOS",
	
	[parameter(Mandatory = $false, ParameterSetName = "BIOSUpdate", HelpMessage = "Define the operational mode, either Production or Pilot, for when calling ConfigMgr WebService to only return objects matching the selected operational mode.")]
	[parameter(Mandatory = $false, ParameterSetName = "BareMetal")]
	[parameter(Mandatory = $true, ParameterSetName = "Debug")]
	[parameter(Mandatory = $false, ParameterSetName = "XMLPackage")]
	[ValidateNotNullOrEmpty()]
	[ValidateSet("Production", "Pilot")]
	[string]$OperationalMode = "Production",
	
	[parameter(Mandatory = $false, ParameterSetName = "Debug", HelpMessage = "Override the automatically detected computer manufacturer when running in debug mode.")]
	[ValidateNotNullOrEmpty()]
	[ValidateSet("Hewlett-Packard", "HP", "Dell", "Lenovo", "Microsoft", "Fujitsu", "Panasonic", "Viglen", "AZW")]
	[string]$Manufacturer,
	
	[parameter(Mandatory = $false, ParameterSetName = "Debug", HelpMessage = "Override the automatically detected computer model when running in debug mode.")]
	[ValidateNotNullOrEmpty()]
	[string]$ComputerModel,
	
	[parameter(Mandatory = $false, ParameterSetName = "Debug", HelpMessage = "Override the automatically detected SystemSKU when running in debug mode.")]
	[ValidateNotNullOrEmpty()]
	[string]$SystemSKU,

	[parameter(Mandatory = $false, ParameterSetName = "BareMetal", HelpMessage = "Force the BIOS package to download and flag for flashing even when the installed version already matches (opt-in; for intentional re-application such as Dell recovery image recreation).")]
	[parameter(Mandatory = $false, ParameterSetName = "BIOSUpdate")]
	[parameter(Mandatory = $false, ParameterSetName = "Debug")]
	[parameter(Mandatory = $false, ParameterSetName = "XMLPackage")]
	[switch]$ForceDownload,
	[ValidateRange(5, 300)][int]$AdminServiceTimeoutSeconds = 90,
	[ValidateRange(60, 7200)][int]$ProcessTimeoutSeconds = 1800
)
Begin {
	Import-Module (Join-Path $PSScriptRoot 'OSDAutomation.Client.psm1') -ErrorAction Stop
	
	# Load Microsoft.SMS.TSEnvironment COM object
	if ($PSCmdLet.ParameterSetName -notlike "Debug") {
		try {
			$TSEnvironment = New-Object -ComObject "Microsoft.SMS.TSEnvironment" -ErrorAction Stop
			foreach ($variable in @('NewBIOSAvailable','DATBIOSRestartRequired','DATBIOSVerified')) { $TSEnvironment.Value($variable) = 'False' }
			foreach ($variable in @('OSDBIOSPackage01','OSDBIOSExpectedVersion','OSDBIOSPlatformIds','DATBIOSTargetVersion','DATBIOSSuspendedByUs','DATBIOSFlashExitCode')) { $TSEnvironment.Value($variable) = '' }
			$TSEnvironment.Value('DATBIOSResult') = 'NotSelected'
		} catch [System.Exception] {
			Write-Warning -Message "Unable to construct Microsoft.SMS.TSEnvironment object"; exit 1
		}
	}

	# Set Security Protocol (TLS) 
	[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}
Process {
	# Set Log Path
	switch ($PSCmdLet.ParameterSetName) {
		"Debug" {
			$LogsDirectory = Join-Path -Path $env:SystemRoot -ChildPath "Temp"
		}
		default {
			$LogsDirectory = $Script:TSEnvironment.Value("_SMSTSLogPath")
		}
	}
	
	# Functions
	function Write-CMLogEntry {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Value added to the log file.")]
			[ValidateNotNullOrEmpty()]
			[string]$Value,
			
			[parameter(Mandatory = $true, HelpMessage = "Severity for the log entry. 1 for Informational, 2 for Warning and 3 for Error.")]
			[ValidateNotNullOrEmpty()]
			[ValidateSet("1", "2", "3")]
			[string]$Severity,
			
			[parameter(Mandatory = $false, HelpMessage = "Name of the log file that the entry will written to.")]
			[ValidateNotNullOrEmpty()]
			[string]$FileName = "ApplyBIOSPackage.log"
		)
		# Determine log file location
		$LogFilePath = Join-Path -Path $LogsDirectory -ChildPath $FileName
		
		# Construct time stamp for log entry
		if (-not (Test-Path -Path 'variable:global:TimezoneBias')) {
			[string]$global:TimezoneBias = [System.TimeZoneInfo]::Local.GetUtcOffset((Get-Date)).TotalMinutes
			if ($TimezoneBias -match "^-") {
				$TimezoneBias = $TimezoneBias.Replace('-', '+')
			} else {
				$TimezoneBias = '-' + $TimezoneBias
			}
		}
		$Time = -join @((Get-Date -Format "HH:mm:ss.fff"), $TimezoneBias)
		
		# Construct date for log entry
		$Date = (Get-Date -Format "MM-dd-yyyy")
		
		# Construct context for log entry
		$Context = $([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
		
		# Construct final log entry
		$LogText = "<![LOG[$($Value)]LOG]!><time=""$($Time)"" date=""$($Date)"" component=""ApplyBIOSPackage"" context=""$($Context)"" type=""$($Severity)"" thread=""$($PID)"" file="""">"
		
		# Add value to log file
		try {
			Out-File -InputObject $LogText -Append -NoClobber -Encoding Default -FilePath $LogFilePath -ErrorAction Stop
		} catch [System.Exception] {
			Write-Warning -Message "Unable to append log entry to ApplyBIOSPackage.log file. Error message at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)"
		}
	}
	
	function Invoke-Executable {
		param([Parameter(Mandatory)][string]$FilePath, [string]$Arguments)
		try {
			$result = Invoke-OSDClientProcess -FilePath $FilePath -RawArguments $Arguments -TimeoutSeconds $ProcessTimeoutSeconds
			return $result.ExitCode
		} catch {
			Write-CMLogEntry -Value "Execution failed or its result is unknown: $FilePath. $($_.Exception.Message)" -Severity 3
			throw
		}
	}
	
	function Invoke-CMDownloadContent {
		param (
			[parameter(Mandatory = $true, ParameterSetName = "NoPath", HelpMessage = "Specify a PackageID that will be downloaded.")]
			[Parameter(ParameterSetName = "CustomPath")]
			[ValidateNotNullOrEmpty()]
			[ValidatePattern("^[A-Z0-9]{3}[A-F0-9]{5}$")]
			[string]$PackageID,
			
			[parameter(Mandatory = $true, ParameterSetName = "NoPath", HelpMessage = "Specify the download location type.")]
			[Parameter(ParameterSetName = "CustomPath")]
			[ValidateNotNullOrEmpty()]
			[ValidateSet("Custom", "TSCache", "CCMCache")]
			[string]$DestinationLocationType,
			
			[parameter(Mandatory = $true, ParameterSetName = "NoPath", HelpMessage = "Save the download location to the specified variable name.")]
			[Parameter(ParameterSetName = "CustomPath")]
			[ValidateNotNullOrEmpty()]
			[string]$DestinationVariableName,
			
			[parameter(Mandatory = $true, ParameterSetName = "CustomPath", HelpMessage = "When location type is specified as Custom, specify the custom path.")]
			[ValidateNotNullOrEmpty()]
			[string]$CustomLocationPath
		)
		# Set OSDDownloadDownloadPackages
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDownloadPackages to: $($PackageID)" -Severity 1
		$TSEnvironment.Value("OSDDownloadDownloadPackages") = "$($PackageID)"
		
		# Set OSDDownloadDestinationLocationType
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationLocationType to: $($DestinationLocationType)" -Severity 1
		$TSEnvironment.Value("OSDDownloadDestinationLocationType") = "$($DestinationLocationType)"
		
		# Set OSDDownloadDestinationVariable
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationVariable to: $($DestinationVariableName)" -Severity 1
		$TSEnvironment.Value("OSDDownloadDestinationVariable") = "$($DestinationVariableName)"
		
		# Set OSDDownloadDestinationPath
		if ($DestinationLocationType -like "Custom") {
			Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationPath to: $($CustomLocationPath)" -Severity 1
			$TSEnvironment.Value("OSDDownloadDestinationPath") = "$($CustomLocationPath)"
		}
		
		# Set SMSTSDownloadRetryCount to 1000 to overcome potential BranchCache issue that will cause 'SendWinHttpRequest failed. 80072efe'
		$TSEnvironment.Value("SMSTSDownloadRetryCount") = 1000
		
		# Invoke download of package content
		try {
			if ($TSEnvironment.Value("_SMSTSInWinPE") -eq $false) {
				Write-CMLogEntry -Value " - Starting package content download process (FullOS), this might take some time" -Severity 1
				$ReturnCode = Invoke-Executable -FilePath (Join-Path -Path $env:windir -ChildPath "CCM\OSDDownloadContent.exe")
			} else {
				Write-CMLogEntry -Value " - Starting package content download process (WinPE), this might take some time" -Severity 1
				$ReturnCode = Invoke-Executable -FilePath "OSDDownloadContent.exe"
			}
			
			# Reset SMSTSDownloadRetryCount to 5 after attempted download
			$TSEnvironment.Value("SMSTSDownloadRetryCount") = 5
			
			# Match on return code
			if ($ReturnCode -eq 0) {
				Write-CMLogEntry -Value " - Successfully downloaded package content with PackageID: $($PackageID)" -Severity 1
			} else {
				Write-CMLogEntry -Value " - Failed to download package content with PackageID '$($PackageID)'. Return code was: $($ReturnCode)" -Severity 3
				
				# Throw terminating error
				$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
				$PSCmdlet.ThrowTerminatingError($ErrorRecord)
			}
		} catch [System.Exception] {
			Write-CMLogEntry -Value " - An error occurred while attempting to download package content. Error message: $($_.Exception.Message)" -Severity 3
			
			# Throw terminating error
			$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
			$PSCmdlet.ThrowTerminatingError($ErrorRecord)
		}
		
		return $ReturnCode
	}
	
	function Invoke-CMResetDownloadContentVariables {
		# Set OSDDownloadDownloadPackages
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDownloadPackages to a blank value" -Severity 1
		$TSEnvironment.Value("OSDDownloadDownloadPackages") = [System.String]::Empty
		
		# Set OSDDownloadDestinationLocationType
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationLocationType to a blank value" -Severity 1
		$TSEnvironment.Value("OSDDownloadDestinationLocationType") = [System.String]::Empty
		
		# Set OSDDownloadDestinationVariable
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationVariable to a blank value" -Severity 1
		$TSEnvironment.Value("OSDDownloadDestinationVariable") = [System.String]::Empty
		
		# Set OSDDownloadDestinationPath
		Write-CMLogEntry -Value " - Setting task sequence variable OSDDownloadDestinationPath to a blank value" -Severity 1
		$TSEnvironment.Value("OSDDownloadDestinationPath") = [System.String]::Empty
	}
	
	function New-TerminatingErrorRecord {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the exception message details.")]
			[ValidateNotNullOrEmpty()]
			[string]$Message,
			
			[parameter(Mandatory = $false, HelpMessage = "Specify the violation exception causing the error.")]
			[ValidateNotNullOrEmpty()]
			[string]$Exception = "System.Management.Automation.RuntimeException",
			
			[parameter(Mandatory = $false, HelpMessage = "Specify the error category of the exception causing the error.")]
			[ValidateNotNullOrEmpty()]
			[System.Management.Automation.ErrorCategory]$ErrorCategory = [System.Management.Automation.ErrorCategory]::NotImplemented,
			
			[parameter(Mandatory = $false, HelpMessage = "Specify the target object causing the error.")]
			[ValidateNotNullOrEmpty()]
			[string]$TargetObject = ([string]::Empty)
		)
		# Construct new error record to be returned from function based on parameter inputs
		$SystemException = New-Object -TypeName $Exception -ArgumentList $Message
		$ErrorRecord = New-Object -TypeName System.Management.Automation.ErrorRecord -ArgumentList @($SystemException, $ErrorID, $ErrorCategory, $TargetObject)
		
		# Handle return value
		return $ErrorRecord
	}

	function ConvertTo-PackageSourceDate {
		<#
		.SYNOPSIS
			Normalise a package SourceDate value into a sortable [datetime].

		.DESCRIPTION
			BIOS package selection sorts on SourceDate to pick the most recently created package.
			From the AdminService the value arrives as an ISO 8601 string or a DateTime, but from the
			XML package logic file it is always a string -- so an unconverted Sort-Object compares text
			rather than time. With a culture formatted stamp such as '03/09/2026 12:00:00' that ordering
			is simply wrong ('12/01/2026' sorts above '03/09/2026'), and an older BIOS package can win
			the selection. Handles ISO 8601, WMI DMTF datetime, culture formatted strings and DateTime
			input, and returns [datetime]::MinValue for missing or unparsable values so those packages
			sort last (oldest) instead of winning by accident.
		#>
		param (
			[parameter(Mandatory = $false, HelpMessage = "The SourceDate value to normalise.")]
			$Value
		)
		if ($null -eq $Value) { return [datetime]::MinValue }
		if ($Value -is [datetime]) { return $Value }

		$DateString = ([string]$Value).Trim()
		if ([string]::IsNullOrEmpty($DateString)) { return [datetime]::MinValue }

		# WMI DMTF datetime, e.g. 20260801120000.000000+000
		if ($DateString -match '^\d{14}\.') {
			try { return [System.Management.ManagementDateTimeConverter]::ToDateTime($DateString) } catch { }
		}

		# Current culture first: logic files written by earlier versions of the Driver Automation Tool
		# carry a culture formatted stamp, and only the local culture reads day/month order correctly.
		# ISO 8601 (written by current versions) parses identically under either culture, so the
		# invariant fallback only ever catches formats the local culture cannot read.
		$ParsedDate = [datetime]::MinValue
		if ([datetime]::TryParse($DateString, [System.Globalization.CultureInfo]::CurrentCulture, [System.Globalization.DateTimeStyles]::None, [ref]$ParsedDate)) { return $ParsedDate }
		if ([datetime]::TryParse($DateString, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$ParsedDate)) { return $ParsedDate }

		return [datetime]::MinValue
	}

	function Get-DeploymentType {
		switch ($PSCmdlet.ParameterSetName) {
			"XMLPackage" {
				# Set required variables for XMLPackage parameter set
				$Script:DeploymentMode = $Script:XMLDeploymentType
				$Script:PackageSource = "XML Package Logic file"
				
				# Define the path for the pre-downloaded XML Package Logic file called DriverPackages.xml
				$script:XMLPackageLogicFile = (Join-Path -Path $TSEnvironment.Value("MDMXMLPackage01") -ChildPath "DriverPackages.xml")
				if (-not (Test-Path -Path $XMLPackageLogicFile)) {
					Write-CMLogEntry -Value " - Failed to locate required 'DriverPackages.xml' logic file for XMLPackage deployment type, ensure it has been pre-downloaded in a Download Package Content step before running this script" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
			}
			default {
				$Script:DeploymentMode = $Script:PSCmdlet.ParameterSetName
				$Script:PackageSource = "AdminService"
			}
		}
	}
	
	function ConvertTo-ObfuscatedUserName {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the user name string to be obfuscated for log output.")]
			[ValidateNotNullOrEmpty()]
			[string]$InputObject
		)
		# Convert input object to a character array
		$UserNameArray = $InputObject.ToCharArray()
		
		# Loop through each character obfuscate every second item, with exceptions of the @ character if present
		for ($i = 0; $i -lt $UserNameArray.Count; $i++) {
			if ($UserNameArray[$i] -notmatch "@") {
				if ($i % 2) {
					$UserNameArray[$i] = "*"
				}
			}
		}
		
		# Join character array and return value
		return -join @($UserNameArray)
	}
	
	function Test-AdminServiceData {
		# Validate correct value have been either set as a TS environment variable or passed as parameter input for service account user name used to authenticate against the AdminService
		if ([string]::IsNullOrEmpty($Script:UserName)) {
			switch ($PSCmdLet.ParameterSetName) {
				"Debug" {
					Write-CMLogEntry -Value " - Required service account user name could not be determined from parameter input" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
				default {
					# Attempt to read TSEnvironment variable MDMUserName
					$Script:UserName = $TSEnvironment.Value("MDMUserName")
					if (-not ([string]::IsNullOrEmpty($Script:UserName))) {
						# Obfuscate user name
						$ObfuscatedUserName = ConvertTo-ObfuscatedUserName -InputObject $Script:UserName
						
						Write-CMLogEntry -Value " - Successfully read service account user name from TS environment variable 'MDMUserName': $($ObfuscatedUserName)" -Severity 1
					} else {
						Write-CMLogEntry -Value " - Required service account user name could not be determined from TS environment variable" -Severity 3
						
						# Throw terminating error
						$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
						$PSCmdlet.ThrowTerminatingError($ErrorRecord)
					}
				}
			}
		} else {
			# Obfuscate user name
			$ObfuscatedUserName = ConvertTo-ObfuscatedUserName -InputObject $Script:UserName
			
			Write-CMLogEntry -Value " - Successfully read service account user name from parameter input: $($ObfuscatedUserName)" -Severity 1
		}
		
		# Validate correct value have been either set as a TS environment variable or passed as parameter input for service account password used to authenticate against the AdminService
		if ([string]::IsNullOrEmpty($Script:Password)) {
			switch ($Script:PSCmdLet.ParameterSetName) {
				"Debug" {
					Write-CMLogEntry -Value " - Required service account password could not be determined from parameter input" -Severity 3
				}
				default {
					# Attempt to read TSEnvironment variable MDMPassword
					$Script:Password = $TSEnvironment.Value("MDMPassword")
					if (-not ([string]::IsNullOrEmpty($Script:Password))) {
						Write-CMLogEntry -Value " - Successfully read service account password from TS environment variable 'MDMPassword': ********" -Severity 1
					} else {
						Write-CMLogEntry -Value " - Required service account password could not be determined from TS environment variable" -Severity 3
						
						# Throw terminating error
						$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
						$PSCmdlet.ThrowTerminatingError($ErrorRecord)
					}
				}
			}
		} else {
			Write-CMLogEntry -Value " - Successfully read service account password from parameter input: ********" -Severity 1
		}
		
		# Resolve the optional AdminService certificate thumbprint. It is only needed when the
		# AdminService certificate does not chain to a root this machine trusts, and it is what lets
		# a self-signed binding be accepted without also trusting every other certificate presented.
		if ((-not ([string]::IsNullOrWhiteSpace($CertificateThumbprint))) -or ($Script:PSCmdLet.ParameterSetName -like "Debug")) {
			$Script:CertificateThumbprint = $CertificateThumbprint
		}
		else {
			$Script:CertificateThumbprint = $TSEnvironment.Value("MDMCertificateThumbprint")
		}
		if (-not ([string]::IsNullOrWhiteSpace($Script:CertificateThumbprint))) {
			Write-CMLogEntry -Value " - An AdminService certificate thumbprint is configured and will be used if the endpoint certificate does not validate normally" -Severity 1
		}
		
		# Validate that if determined AdminService endpoint type is external, that additional required TS environment variables are available
		if ($Script:AdminServiceEndpointType -like "External") {
			if ($Script:PSCmdLet.ParameterSetName -notlike "Debug") {
				# Attempt to read TSEnvironment variable MDMExternalEndpoint
				$Script:ExternalEndpoint = $TSEnvironment.Value("MDMExternalEndpoint")
				if (-not ([string]::IsNullOrEmpty($Script:ExternalEndpoint))) {
					Write-CMLogEntry -Value " - Successfully read external endpoint address for AdminService through CMG from TS environment variable 'MDMExternalEndpoint': $($Script:ExternalEndpoint)" -Severity 1
				} else {
					Write-CMLogEntry -Value " - Required external endpoint address for AdminService through CMG could not be determined from TS environment variable" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
				
				# Attempt to read TSEnvironment variable MDMClientID
				$Script:ClientID = $TSEnvironment.Value("MDMClientID")
				if (-not ([string]::IsNullOrEmpty($Script:ClientID))) {
					Write-CMLogEntry -Value " - Successfully read client identification for AdminService through CMG from TS environment variable 'MDMClientID': $($Script:ClientID)" -Severity 1
				} else {
					Write-CMLogEntry -Value " - Required client identification for AdminService through CMG could not be determined from TS environment variable" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
				
				# Attempt to read TSEnvironment variable MDMTenantName
				$Script:TenantName = $TSEnvironment.Value("MDMTenantName")
				if (-not ([string]::IsNullOrEmpty($Script:TenantName))) {
					Write-CMLogEntry -Value " - Successfully read client identification for AdminService through CMG from TS environment variable 'MDMTenantName': $($Script:TenantName)" -Severity 1
				} else {
					Write-CMLogEntry -Value " - Required client identification for AdminService through CMG could not be determined from TS environment variable" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
				
				# Attempt to read TSEnvironment variable MDMApplicationIDURI
				$Script:ApplicationIDURI = $TSEnvironment.Value("MDMApplicationIDURI")
				if (-not ([string]::IsNullOrEmpty($Script:ApplicationIDURI))) {
					Write-CMLogEntry -Value " - Successfully read Application ID URI from TS environment variable 'MDMApplicationIDURI': $($Script:ApplicationIDURI)" -Severity 1
				} else {
					Write-CMLogEntry -Value " - Using standard Application ID URI value: https://ConfigMgrService" -Severity 2
					$Script:ApplicationIDURI = "https://ConfigMgrService"
				}
			}
		}
	}
	
	function Get-AdminServiceEndpointType {
		switch ($Script:DeploymentMode) {
			"BareMetal" {
				$SMSInWinPE = $TSEnvironment.Value("_SMSTSInWinPE")
				if ($SMSInWinPE -eq $true) {
					Write-CMLogEntry -Value " - Detected that script was running within a task sequence in WinPE phase, automatically configuring AdminService endpoint type" -Severity 1
					$Script:AdminServiceEndpointType = "Internal"
				} else {
					Write-CMLogEntry -Value " - Detected that script was not running in WinPE of a bare metal deployment type, this is not a supported scenario" -Severity 3
					
					# Throw terminating error
					$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
					$PSCmdlet.ThrowTerminatingError($ErrorRecord)
				}
			}
			"Debug" {
				$Script:AdminServiceEndpointType = "Internal"
			}
			default {
				Write-CMLogEntry -Value " - Attempting to determine AdminService endpoint type based on current active Management Point candidates and from ClientInfo class" -Severity 1
				
				# Determine active MP candidates and if 
				$ActiveMPCandidates = Get-WmiObject -Namespace "root\ccm\LocationServices" -Class "SMS_ActiveMPCandidate"
				$ActiveMPInternalCandidatesCount = ($ActiveMPCandidates | Where-Object {
						$PSItem.Type -like "Assigned"
					} | Measure-Object).Count
				$ActiveMPExternalCandidatesCount = ($ActiveMPCandidates | Where-Object {
						$PSItem.Type -like "Internet"
					} | Measure-Object).Count
				
				# Determine if ConfigMgr client has detected if the computer is currently on internet or intranet
				$CMClientInfo = Get-WmiObject -Namespace "root\ccm" -Class "ClientInfo"
				switch ($CMClientInfo.InInternet) {
					$true {
						if ($ActiveMPExternalCandidatesCount -ge 1) {
							$Script:AdminServiceEndpointType = "External"
						} else {
							Write-CMLogEntry -Value " - Detected as an Internet client but unable to determine External AdminService endpoint, bailing out" -Severity 3
							
							# Throw terminating error
							$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
							$PSCmdlet.ThrowTerminatingError($ErrorRecord)
						}
					}
					$false {
						if ($ActiveMPInternalCandidatesCount -ge 1) {
							$Script:AdminServiceEndpointType = "Internal"
						} else {
							Write-CMLogEntry -Value " - Detected as an Intranet client but unable to determine Internal AdminService endpoint, bailing out" -Severity 3
							
							# Throw terminating error
							$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
							$PSCmdlet.ThrowTerminatingError($ErrorRecord)
						}
					}
				}
			}
		}
		Write-CMLogEntry -Value " - Determined AdminService endpoint type as: $($AdminServiceEndpointType)" -Severity 1
	}
	
	function Set-AdminServiceEndpointURL {
		switch ($Script:AdminServiceEndpointType) {
			"Internal" {
				$Script:AdminServiceURL = "https://{0}/AdminService/wmi" -f $Endpoint
			}
			"External" {
				$Script:AdminServiceURL = "{0}/wmi" -f $ExternalEndpoint
			}
		}
		Write-CMLogEntry -Value " - Setting 'AdminServiceURL' variable to: $($Script:AdminServiceURL)" -Severity 1
	}
	
	function Read-AuthErrorDetail {
		<#
		.SYNOPSIS
			Return the reason Microsoft Entra ID rejected a token request.

		.DESCRIPTION
			Entra returns the reason as JSON in the response body, while the exception message alone
			is only the HTTP status, e.g. "The remote server returned an error: (400) Bad Request".
			The body carries an AADSTS code that names the actual cause, which is the difference
			between a diagnosable task sequence failure and a dead end:

			  AADSTS50126    the user name or password is wrong
			  AADSTS50076    the account requires multi-factor authentication
			  AADSTS50079    the account must enrol for multi-factor authentication
			  AADSTS53003    access blocked by a Conditional Access policy
			  AADSTS65001    the client app has no consent for the requested resource
			  AADSTS7000218  the client app is not enabled for public client flows

			Falls back to the exception message when the body cannot be read.
		#>
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the error record captured from the token request.")]
			[ValidateNotNullOrEmpty()]
			$ErrorRecord
		)
		try {
			$ResponseStream = $ErrorRecord.Exception.Response.GetResponseStream()
			$ResponseStream.Position = 0
			$StreamReader = New-Object -TypeName System.IO.StreamReader -ArgumentList $ResponseStream
			$ErrorDetail = $StreamReader.ReadToEnd() | ConvertFrom-Json

			# error_description is multi-line; the first line carries the AADSTS code and the reason
			$Description = ($ErrorDetail.error_description -split "`r?`n")[0]

			# Handle return value
			return "$($ErrorDetail.error): $($Description)"
		} catch [System.Exception] {
			# Handle return value
			return $ErrorRecord.Exception.Message
		}
	}

	function Get-AuthToken {
		<#
		.SYNOPSIS
			Retrieve an access token for the AdminService from Microsoft Entra ID.

		.DESCRIPTION
			Requests the token directly from the Entra ID token endpoint. This previously ran through
			the PSIntuneAuth module, which loads ADAL out of the AzureAD module and installs both from
			the PSGallery on demand. The AzureAD module was retired in October 2025, so that path no
			longer works at all -- and installing modules inside WinPE required the NuGet provider, a
			reachable PSGallery and a writable module path, three failure modes in the most fragile
			part of a deployment, to obtain what is a single HTTPS POST.

			The grant is unchanged: a delegated (user) token requested by the CMG native client app,
			for the CMG server app as the audience, using the v1.0 endpoint and a 'resource' value.
			That is precisely what the module was doing underneath, so no app registration or task
			sequence variable has to change.
		#>
		# Reuse a cached token while more than five minutes of its lifetime remain. A BIOS package
		# phase on a slow link can outlive a token, and nothing here refreshed one previously.
		if (($null -ne $Script:AuthTokenExpiry) -and ((Get-Date) -lt $Script:AuthTokenExpiry.AddMinutes(-5))) {
			Write-CMLogEntry -Value " - Reusing cached authentication token, valid until $($Script:AuthTokenExpiry.ToString("u"))" -Severity 1
			return
		}

		$TokenEndpointUri = "https://login.microsoftonline.com/$($TenantName)/oauth2/token"
		$TokenRequestBody = @{
			grant_type = "password"
			client_id  = $ClientID
			resource   = $ApplicationIDURI
			username   = $Credential.UserName
			password   = $Credential.GetNetworkCredential().Password
		}

		try {
			# Retrieve authentication token
			Write-CMLogEntry -Value " - Attempting to retrieve authentication token using native client with ID: $($ClientID)" -Severity 1
			Write-CMLogEntry -Value " - Requesting token for resource: $($ApplicationIDURI)" -Severity 1
			$TokenResponse = Invoke-RestMethod -Method Post -Uri $TokenEndpointUri -Body $TokenRequestBody -ContentType "application/x-www-form-urlencoded" -UseBasicParsing -TimeoutSec $AdminServiceTimeoutSeconds -MaximumRedirection 0 -ErrorAction Stop

			# Headers only -- every value in this table is sent as an HTTP header on each AdminService
			# call, so the token expiry is held separately rather than added here
			$Script:AuthToken = @{
				"Content-Type"  = "application/json"
				"Authorization" = "Bearer $($TokenResponse.access_token)"
			}
			$Script:AuthTokenExpiry = (Get-Date).AddSeconds([int]$TokenResponse.expires_in)
			Write-CMLogEntry -Value " - Successfully retrieved authentication token, valid until $($Script:AuthTokenExpiry.ToString("u"))" -Severity 1
		} catch [System.Exception] {
			Write-CMLogEntry -Value " - Failed to retrieve authentication token. Error message: $(Read-AuthErrorDetail -ErrorRecord $PSItem)" -Severity 3

			# Throw terminating error
			$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
			$PSCmdlet.ThrowTerminatingError($ErrorRecord)
		}
	}
	


	function New-AuthCredential {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the user name to construct a credential object for.")]
			[ValidateNotNullOrEmpty()]
			[string]$UserName
		)
		$EncryptedPassword = ConvertTo-SecureString -String $Script:Password -AsPlainText -Force

		# Handle return value
		return (New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList @($UserName, $EncryptedPassword))
	}


	function Get-AuthCredential {
		# One explicitly configured identity; no domain guessing after denial.
		$Script:Credential = New-AuthCredential -UserName $Script:UserName
	}
	
	function Get-AdminServiceItem {
		param([Parameter(Mandatory)][string]$Resource)
		$params = @{ BaseUri = $Script:AdminServiceURL; Resource = $Resource; TimeoutSeconds = $AdminServiceTimeoutSeconds; CertificateThumbprint = $Script:CertificateThumbprint }
		$params.Logger = { param($Message, $Severity) Write-CMLogEntry -Value $Message -Severity $Severity }
		if ($Script:AdminServiceEndpointType -eq 'External') { $params.Headers = $Script:AuthToken }
		else { $params.Credential = $Script:Credential }
		try { return Invoke-OSDAdminServiceGet @params }
		catch {
			Write-CMLogEntry -Value "AdminService failed within the configured scope. Verify the configured account, certificate and server-side RBAC. No alternate identity is attempted. $($_.Exception.Message)" -Severity 3
			throw
		}
	}
	
	function Get-BIOSPackages {
		try {
			# Retrieve BIOS packages but filter out matches depending on script operational mode
			switch ($OperationalMode) {
				"Production" {
					if ($Script:PSCmdlet.ParameterSetName -like "XMLPackage") {
						Write-CMLogEntry -Value " - Reading XML content logic file BIOS package entries" -Severity 1
						$Packages = ((Read-OSDClientSafeXml -Path $XMLPackageLogicFile).ArrayOfCMPackage).CMPackage | Where-Object {
							$_.Name -notmatch "Pilot" -and $_.Name -notmatch "Legacy" -and $_.Name -match $Filter
						}
					} else {
						Write-CMLogEntry -Value " - Querying AdminService for BIOS package instances" -Severity 1
						$Packages = Get-AdminServiceItem -Resource (New-OSDAdminPackageResource -NameFilter $Filter -Manufacturer $ComputerData.Manufacturer) | Where-Object {
							$_.Name -notmatch "Pilot" -and $_.Name -notmatch "Retired"
						}
					}
					
				}
				"Pilot" {
					if ($Script:PSCmdlet.ParameterSetName -like "XMLPackage") {
						Write-CMLogEntry -Value " - Reading XML content logic file BIOS package entries" -Severity 1
						$Packages = ((Read-OSDClientSafeXml -Path $XMLPackageLogicFile).ArrayOfCMPackage).CMPackage | Where-Object {
							$_.Name -match "Pilot" -and $_.Name -match $Filter
						}
					} else {
						Write-CMLogEntry -Value " - Querying AdminService for BIOS package instances" -Severity 1
						$Packages = Get-AdminServiceItem -Resource (New-OSDAdminPackageResource -NameFilter $Filter -Manufacturer $ComputerData.Manufacturer) | Where-Object {
							$_.Name -match "Pilot"
						}
					}
				}
			}
			
			# Handle return value
			if ($null -ne $Packages) {
				Write-CMLogEntry -Value " - Retrieved a total of '$(($Packages | Measure-Object).Count)' BIOS packages from $($Script:PackageSource) matching operational mode: $($OperationalMode)" -Severity 1
				return $Packages
			} else {
				Write-CMLogEntry -Value " - Retrieved a total of '0' BIOS packages from $($Script:PackageSource) matching operational mode: $($OperationalMode)" -Severity 3
				
				# Throw terminating error
				$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
				$PSCmdlet.ThrowTerminatingError($ErrorRecord)
			}
		} catch [System.Exception] {
			Write-CMLogEntry -Value " - An error occurred while calling $($Script:PackageSource) for a list of available BIOS packages. Error message: $($_.Exception.Message)" -Severity 3
			
			# Throw terminating error
			$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
			$PSCmdlet.ThrowTerminatingError($ErrorRecord)
		}
	}
	
	function Get-ComputerData {
		# Create a custom object for computer details gathered from local WMI
		$ComputerDetails = [PSCustomObject]@{
			Manufacturer = $null
			Model = $null
			SystemSKU = $null
			FallbackSKU = $null
		}
		
		# Gather computer details based upon specific computer manufacturer
		$ComputerSystem = Get-CimInstance -ClassName Win32_ComputerSystem -OperationTimeoutSec 20 -ErrorAction Stop
		$ComputerManufacturer = ([string]$ComputerSystem.Manufacturer).Trim()
		
		# Wrapped in try/catch so a failure in any manufacturer-specific WMI/parse step (e.g. a null
		# BaseBoardProduct, a short Lenovo Model for SubString, or a Dell OEMString without a bracketed
		# SKU) is logged with the manufacturer context, instead of surfacing only as a generic error
		# later, and so a non-critical sub-step failure does not abort detection.
		try {
		switch -Wildcard ($ComputerManufacturer) {
			"*Microsoft*" {
				$ComputerDetails.Manufacturer = "Microsoft"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = Get-WmiObject -Namespace "root\wmi" -Class "MS_SystemInformation" | Select-Object -ExpandProperty SystemSKU
			}
			"*HP*" {
				$ComputerDetails.Manufacturer = "HP"
				$ComputerDetails.Model = ([string]$ComputerSystem.Model).Trim()
				$ComputerDetails.SystemSKU = Get-OSDHPPlatformId
			}
			"*Hewlett-Packard*" {
				$ComputerDetails.Manufacturer = "HP"
				$ComputerDetails.Model = ([string]$ComputerSystem.Model).Trim()
				$ComputerDetails.SystemSKU = Get-OSDHPPlatformId
			}
			"*Dell*" {
				$ComputerDetails.Manufacturer = "Dell"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = Get-OSDDellPlatformId
				$ComputerDetails.FallbackSKU = $ComputerDetails.SystemSKU
			}
			"*Lenovo*" {
				$ComputerDetails.Manufacturer = "Lenovo"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystemProduct" | Select-Object -ExpandProperty Version).Trim()
				$ComputerDetails.SystemSKU = ((Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).SubString(0, 4)).Trim()
			}
			"*Panasonic*" {
				$ComputerDetails.Manufacturer = "Panasonic Corporation"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = (Get-CIMInstance -ClassName "MS_SystemInformation" -NameSpace "root\WMI").BaseBoardProduct.Trim()
			}
			"*Viglen*" {
				$ComputerDetails.Manufacturer = "Viglen"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = (Get-WmiObject -Class "Win32_BaseBoard" | Select-Object -ExpandProperty SKU).Trim()
			}
			"*AZW*" {
				$ComputerDetails.Manufacturer = "AZW"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = (Get-CIMInstance -ClassName "MS_SystemInformation" -NameSpace root\WMI).BaseBoardProduct.Trim()
			}
			"*Fujitsu*" {
				$ComputerDetails.Manufacturer = "Fujitsu"
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				$ComputerDetails.SystemSKU = (Get-WmiObject -Class "Win32_BaseBoard" | Select-Object -ExpandProperty SKU).Trim()
			}
			default {
				# =============================================================================
				# CUSTOM / UNLISTED MANUFACTURER -- ADD SUPPORT HERE
				# -----------------------------------------------------------------------------
				# This default branch is reached when the detected Win32_ComputerSystem
				# Manufacturer value does not match any of the wildcards above. It performs a
				# best-effort generic detection (Manufacturer + Model only) so that
				# ComputerModel-based package matching can still work, and logs a warning that
				# the manufacturer is not explicitly supported.
				#
				# To add full support for a new manufacturer, copy the template below into its
				# own "*<Manufacturer>*" branch above. The wildcard must match the value reported
				# by:  (Get-WmiObject -Class Win32_ComputerSystem).Manufacturer
				# Populate the three key properties from the correct WMI/CIM source for that OEM.
				# The SystemSKU source differs per vendor -- for example:
				#   Dell     -> (Get-CIMInstance -ClassName MS_SystemInformation -Namespace root\WMI).SystemSku
				#   HP       -> (Get-CIMInstance -ClassName MS_SystemInformation -Namespace root\WMI).BaseBoardProduct
				#   Lenovo   -> first 4 characters of Win32_ComputerSystem.Model (the machine type)
				#   Others   -> Win32_BaseBoard SKU or Product
				#
				# Template (add as a new branch above and adjust the values):
				#   "*Acme*" {
				#       $ComputerDetails.Manufacturer = "Acme"
				#       $ComputerDetails.Model        = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				#       $ComputerDetails.SystemSKU    = (Get-WmiObject -Class "Win32_BaseBoard" | Select-Object -ExpandProperty SKU).Trim()
				#   }
				#
				# IMPORTANT: adding a branch here is not sufficient on its own. The new
				# manufacturer name must ALSO be added to the $Manufacturers allow-list inside
				# the Get-BIOSUpdate function, otherwise any matched packages are filtered out.
				# =============================================================================
				$ComputerDetails.Manufacturer = $ComputerManufacturer
				$ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim()
				# SystemSKU intentionally left unset -- add the correct source for this OEM using the template above.
				Write-CMLogEntry -Value " - Manufacturer '$($ComputerManufacturer)' is not explicitly supported. Using best-effort model detection only. To add full support, see the CUSTOM / UNLISTED MANUFACTURER template in the Get-ComputerData function and add the manufacturer to the `$Manufacturers allow-list in Get-BIOSUpdate." -Severity 2
			}
		}
		}
		catch [System.Exception] {
			Write-CMLogEntry -Value " - An error occurred while gathering computer details for manufacturer '$($ComputerManufacturer)'. Error message: $($_.Exception.Message)" -Severity 3
			if ($ComputerDetails.Manufacturer -in @('HP','Dell')) { throw }
			# Best-effort fallback so downstream computer-model matching can still proceed.
			if ([string]::IsNullOrEmpty($ComputerDetails.Manufacturer)) { $ComputerDetails.Manufacturer = $ComputerManufacturer }
			if ([string]::IsNullOrEmpty($ComputerDetails.Model)) {
				try { $ComputerDetails.Model = (Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty Model).Trim() } catch { Write-CMLogEntry -Value " - Unable to determine computer model during fallback. Error message: $($_.Exception.Message)" -Severity 3 }
			}
		}
		
		# Handle overriding computer details if debug mode and additional parameters was specified
		if ($Script:PSCmdlet.ParameterSetName -like "Debug") {
			if (-not ([string]::IsNullOrEmpty($Manufacturer))) {
				$ComputerDetails.Manufacturer = $Manufacturer
			}
			if (-not ([string]::IsNullOrEmpty($ComputerModel))) {
				$ComputerDetails.Model = $ComputerModel
			}
			if (-not ([string]::IsNullOrEmpty($SystemSKU))) {
				$ComputerDetails.SystemSKU = $SystemSKU
			}
		}
		
		# Handle output to log file for computer details
		Write-CMLogEntry -Value " - Computer manufacturer determined as: $($ComputerDetails.Manufacturer)" -Severity 1
		Write-CMLogEntry -Value " - Computer model determined as: $($ComputerDetails.Model)" -Severity 1
		
		# Handle output to log file for computer SystemSKU
		if (-not ([string]::IsNullOrEmpty($ComputerDetails.SystemSKU))) {
			Write-CMLogEntry -Value " - Computer SystemSKU determined as: $($ComputerDetails.SystemSKU)" -Severity 1
		} else {
			Write-CMLogEntry -Value " - Computer SystemSKU determined as: <null>" -Severity 2
		}
		
		# Handle output to log file for Fallback SKU
		if (-not ([string]::IsNullOrEmpty($ComputerDetails.FallBackSKU))) {
			Write-CMLogEntry -Value " - Computer Fallback SystemSKU determined as: $($ComputerDetails.FallBackSKU)" -Severity 1
		}
		
		# Handle return value from function
		return $ComputerDetails
	}
	
	function Get-ComputerSystemType {
		$ComputerSystemType = Get-WmiObject -Class "Win32_ComputerSystem" | Select-Object -ExpandProperty "Model"
		if ($ComputerSystemType -notin @("Virtual Machine", "VMware Virtual Platform", "VirtualBox", "HVM domU", "KVM", "VMWare7,1")) {
			Write-CMLogEntry -Value " - Supported computer platform detected, script execution allowed to continue" -Severity 1
		} else {
			if ($Script:PSCmdlet.ParameterSetName -like "Debug") {
				Write-CMLogEntry -Value " - Unsupported computer platform detected, virtual machines are not supported but will be allowed in DebugMode" -Severity 2
			} else {
				Write-CMLogEntry -Value " - Unsupported computer platform detected, virtual machines are not supported" -Severity 3
				
				# Throw terminating error
				$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
				$PSCmdlet.ThrowTerminatingError($ErrorRecord)
			}
		}
	}
	
	function Test-ComputerDetails {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the computer details object from Get-ComputerDetails function.")]
			[ValidateNotNullOrEmpty()]
			[PSCustomObject]$InputObject
		)
		# Construct custom object for computer details validation
		$Script:ComputerDetection = [PSCustomObject]@{
			"ModelDetected" = $false
			"SystemSKUDetected" = $false
		}
		
		if (($null -ne $InputObject.Model) -and (-not ([System.String]::IsNullOrEmpty($InputObject.Model)))) {
			Write-CMLogEntry -Value " - Computer model detection was successful" -Severity 1
			$ComputerDetection.ModelDetected = $true
		}
		
		if (($null -ne $InputObject.SystemSKU) -and (-not ([System.String]::IsNullOrEmpty($InputObject.SystemSKU)))) {
			Write-CMLogEntry -Value " - Computer SystemSKU detection was successful" -Severity 1
			$ComputerDetection.SystemSKUDetected = $true
		}
		
		if (($ComputerDetection.ModelDetected -eq $false) -and ($ComputerDetection.SystemSKUDetected -eq $false)) {
			Write-CMLogEntry -Value " - Computer model and SystemSKU values are missing, script execution is not allowed since required values to continue could not be gathered" -Severity 3
			
			# Throw terminating error
			$ErrorRecord = New-TerminatingErrorRecord -Message ([string]::Empty)
			$PSCmdlet.ThrowTerminatingError($ErrorRecord)
		} else {
			Write-CMLogEntry -Value " - Computer details successfully verified" -Severity 1
		}
	}
	
	function Set-ComputerDetectionMethod {
		if ($ComputerDetection.SystemSKUDetected -eq $true) {
			Write-CMLogEntry -Value " - Determined primary computer detection method: SystemSKU" -Severity 1
			return "SystemSKU"
		} else {
			Write-CMLogEntry -Value " - Determined fallback computer detection method: ComputerModel" -Severity 1
			return "ComputerModel"
		}
	}
	
	function Compare-BIOSVersion {
		param([string]$AvailableBIOSVersion, [string]$AvailableBIOSReleaseDate, [Parameter(Mandatory)][string]$ComputerManufacturer)
		$Script:CandidateIsOlder = $false
		$Script:NewBIOSAvailable = $false
		$currentBios = Get-CimInstance -ClassName Win32_BIOS -OperationTimeoutSec 20 -ErrorAction Stop
		switch -Regex ($ComputerManufacturer) {
			'^(?i:HP|Hewlett-Packard)$' {
				$current = ConvertTo-OSDBIOSVersion ([string]$currentBios.SMBIOSBIOSVersion)
				$target = ConvertTo-OSDBIOSVersion $AvailableBIOSVersion
				$Script:CandidateIsOlder = $target -lt $current
				$Script:NewBIOSAvailable = $target -gt $current -or ($Script:ForceBIOSDownload -and $target -eq $current)
				Write-CMLogEntry -Value "HP BIOS comparison: installed $current, selected $target; newer/equal-forced=$($Script:NewBIOSAvailable), downgrade=$($Script:CandidateIsOlder)." -Severity 1
			}
			'^Dell$' {
				$currentText = ([string]$currentBios.SMBIOSBIOSVersion).Trim()
				if ($currentText -match '^A(\d+)$' -and $AvailableBIOSVersion -match '^A(\d+)$') {
					$current = [int]$currentText.Substring(1); $target = [int]$AvailableBIOSVersion.Substring(1)
				} else {
					$current = ConvertTo-OSDBIOSVersion $currentText; $target = ConvertTo-OSDBIOSVersion $AvailableBIOSVersion
				}
				$Script:CandidateIsOlder = $target -lt $current
				$Script:NewBIOSAvailable = $target -gt $current -or ($Script:ForceBIOSDownload -and $target -eq $current)
			}
			'^Lenovo$' {
				if ($AvailableBIOSReleaseDate -notmatch '^\d{8}$') { throw 'Lenovo BIOS release date is not a valid YYYYMMDD value.' }
				$currentDate = ([string]$currentBios.ReleaseDate).Substring(0, 8)
				$Script:CandidateIsOlder = $AvailableBIOSReleaseDate -lt $currentDate
				$Script:NewBIOSAvailable = $AvailableBIOSReleaseDate -gt $currentDate -or ($Script:ForceBIOSDownload -and $AvailableBIOSReleaseDate -eq $currentDate)
			}
			default { throw "No safe BIOS comparison is implemented for '$ComputerManufacturer'." }
		}
		if ($Script:PSCmdlet.ParameterSetName -notlike 'Debug') { $TSEnvironment.Value('NewBIOSAvailable') = [string]$Script:NewBIOSAvailable }
	}
	
	function Get-BIOSUpdate {
		param (
			[parameter(Mandatory = $true, HelpMessage = "Specify the computer details object from Get-ComputerDetails function.")]
			[ValidateNotNullOrEmpty()]
			[PSCustomObject]$InputObject
		)
		
		# Define machine matching values
		$ComputerSystemType = $InputObject.Model
		$ComputerManufacturer = $InputObject.Manufacturer
		$SystemSKU = $InputObject.SystemSKU
		
		# Supported manufacturers
		$Manufacturers = @("Dell", "Hewlett-Packard", "Lenovo", "Microsoft", "HP")
		
		$PackageList = New-Object -TypeName System.Collections.ArrayList
		
		if ($ComputerSystemType -notin @("Virtual Machine", "VMware Virtual Platform", "VirtualBox", "HVM domU", "KVM")) {
			# Process packages returned from web service
			if ($null -ne $BIOSPackages) {
				if (($null -ne $ComputerSystemType) -and (-not ([System.String]::IsNullOrEmpty($ComputerSystemType))) -or (($null -ne $SystemSKU) -and (-not ([System.String]::IsNullOrEmpty($SystemSKU))))) {
					# Determine computer model detection
					if ([System.String]::IsNullOrEmpty($SystemSKU)) {
						Write-CMLogEntry -Value "Attempting to find a match for BIOS package: $($Package.PackageName) ($($Package.PackageID))" -Severity 1
						Write-CMLogEntry -Value "Computer detection method set to use ComptuerModel" -Severity 1
						$ComputerDetectionMethod = "ComputerModel"
					} else {
						Write-CMLogEntry -Value "Attempting to find a match for BIOS package: $($Package.PackageName) ($($Package.PackageID))" -Severity 1
						Write-CMLogEntry -Value "Computer detection method set to use SystemSKU" -Severity 1
						$ComputerDetectionMethod = "SystemSKU"
					}
					
					# Add packages with matching criteria to list
					foreach ($Package in $BIOSPackages) {
						Write-CMLogEntry -Value "Attempting to find a match for BIOS package: $($Package.Name) ($($Package.PackageID)) $($Package.Version)" -Severity 1
						
						# Computer detection method matching
						$ComputerDetectionResult = $false
						switch ($ComputerManufacturer) {
							"Hewlett-Packard" {
								$PackageNameComputerModel = $Package.Name.Replace("Hewlett-Packard", "HP").Split("-").Trim()[1]
							}
							Default {
								$PackageNameComputerModel = $Package.Name.Split("-", 2).Replace($ComputerManufacturer, "").Trim()[1]
							}
						}
						
						switch ($ComputerDetectionMethod) {
							"ComputerModel" {
								if ($PackageNameComputerModel -like $ComputerSystemType) {
									Write-CMLogEntry -Value "Match found for computer model using detection method: $($ComputerDetectionMethod) ($($ComputerSystemType))" -Severity 1
									$ComputerDetectionResult = $true
								}
							}
							"SystemSKU" {
								# Exact-token SKU match. Previously this used -match, which treats the SKU as a
								# regex and matches substrings -- a short SKU (e.g. "20X1") could match anywhere in
								# the description, or match a package whose SKU merely contains it, producing
								# spurious multi-package matches. Tokenise both sides and compare whole
								# alphanumeric tokens instead.
								$ReportedSKUTokens = @($SystemSKU -split '[^A-Za-z0-9]+' | Where-Object { $_ })
								$PackageSKUTokens = @($Package.Description -split '[^A-Za-z0-9]+' | Where-Object { $_ })
								$SystemSKUMatched = $false
								foreach ($SKUToken in $ReportedSKUTokens) {
									if ($PackageSKUTokens -contains $SKUToken) { $SystemSKUMatched = $true; break }
								}
								if ($SystemSKUMatched) {
									Write-CMLogEntry -Value "Match found for computer model using detection method: $($ComputerDetectionMethod) ($($SystemSKU))" -Severity 1
									$ComputerDetectionResult = $true
								} else {
									Write-CMLogEntry -Value "Unable to match computer model using detection method: $($ComputerDetectionMethod) ($($SystemSKU))" -Severity 2
									if ($PackageNameComputerModel -like $ComputerSystemType) {
										Write-CMLogEntry -Value "Fallback from SystemSKU match found for computer model instead using detection method: $($ComputerDetectionMethod) ($($ComputerSystemType))" -Severity 1
										$ComputerDetectionResult = $true
									}
								}
							}
						}
						
						if ($ComputerDetectionResult -eq $true) {
							# Match model, manufacturer criteria
							if ($Manufacturers -contains $ComputerManufacturer) {
								if ($ComputerManufacturer -match $Package.Manufacturer) {
									Write-CMLogEntry -Value "Match found for computer model and manufacturer: $($Package.Name) ($($Package.PackageID))" -Severity 1
									$PackageList.Add($Package) | Out-Null
								} else {
									Write-CMLogEntry -Value "Package does not meet computer model and manufacturer criteria: $($Package.PackageName) ($($Package.PackageID))" -Severity 2
								}
							}
						}
						
					}
					
					# Process matching items in package list and set task sequence variable
					if ($PackageList.Count -ge 1) {
						Write-CMLogEntry -Value "[BIOSValidation]: Starting BIOS package validation phase" -Severity 1
						# Determine the most current package from list
						if ($PackageList.Count -eq 1) {
							Write-CMLogEntry -Value "BIOS package list contains a single match, attempting to set task sequence variable" -Severity 1
							
							# Check if BIOS package is newer than currently installed
							if ($ComputerManufacturer -match "Dell") {
								Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -ComputerManufacturer $ComputerManufacturer
							} elseif ($ComputerManufacturer -match "Lenovo") {
								Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -AvailableBIOSReleaseDate $(($PackageList[0].Description).Split(":")[2].Trimend(")")) -ComputerManufacturer $ComputerManufacturer
							} elseif ($ComputerManufacturer -match "Hewlett-Packard|HP") {
								Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -ComputerManufacturer $ComputerManufacturer
							} elseif ($ComputerManufacturer -match "Microsoft") {
								$NewBIOSAvailable = $true
							}
							
							if ($Script:PSCmdlet.ParameterSetName -notlike "Debug") {
								# Force download re-applies the matching package even when the version already matches
								if (($TSEnvironment.Value("NewBIOSAvailable") -ne $true) -and ($Script:ForceBIOSDownload -eq $true) -and (-not $Script:CandidateIsOlder)) {
									Write-CMLogEntry -Value "Force BIOS download enabled -- installed version already matches $($PackageList[0].Version); downloading and flagging the package for re-application (e.g. Dell recovery image recreation)" -Severity 2
									$TSEnvironment.Value("NewBIOSAvailable") = $true
								}
								if ($TSEnvironment.Value("NewBIOSAvailable") -eq $true) {
									$TSEnvironment.Value('OSDBIOSExpectedVersion') = [string]$PackageList[0].Version
									if ($PackageList[0].Description -notmatch 'Models included:\s*([A-Za-z0-9,;\s]+)') { throw 'Selected BIOS package has no recognizable platform scope.' }
									$TSEnvironment.Value('OSDBIOSPlatformIds') = $Matches[1].Trim()
									# Attempt to download BIOS package content
									$DownloadInvocation = Invoke-CMDownloadContent -PackageID $($PackageList[0].PackageID) -DestinationLocationType Custom -DestinationVariableName "OSDBIOSPackage" -CustomLocationPath "%_SMSTSMDataPath%\BIOSPackage"
									try {
										# Check for successful package download
										if ($DownloadInvocation -eq 0) {
											Write-CMLogEntry -Value "BIOS update package content downloaded successfully. Update located in: $($TSEnvironment.Value('OSDBIOSPackage01'))" -Severity 1
											Write-CMLogEntry -Value "[BIOSPackageDownload]: Completed BIOS package download phase" -Severity 1
										} else {
											Write-CMLogEntry -Value "BIOS update package content download process returned an unhandled exit code: $($DownloadInvocation)" -Severity 3; exit 13
										}
									} catch [System.Exception] {
										Write-CMLogEntry -Value "An error occurred while downloading the BIOS update (single package match). Error message: $($_.Exception.Message)" -Severity 3; exit 14
									}
								} else {
									Write-CMLogEntry -Value "BIOS is already up to date with the latest $($PackageList[0].PackageVersion) version" -Severity 1
								}
							} else {
								if ($Script:ForceBIOSDownload -eq $true) {
									Write-CMLogEntry -Value "Task sequence engine would have been instructed to download package ID $($PackageList[0].PackageID) to %_SMSTSMDataPath%\BIOSPackage (Force BIOS download enabled)" -Severity 1
								} else {
									Write-CMLogEntry -Value "Task sequence engine would have been instructed to download package ID $($PackageList[0].PackageID) to %_SMSTSMDataPath%\BIOSPackage" -Severity 1
								}
							}

						} elseif ($PackageList.Count -ge 2) {
							Write-CMLogEntry -Value "BIOS package list contains multiple matches, attempting to set task sequence variable" -Severity 1
							
							# Determine the latest BIOS package by creation date
							if ($ComputerManufacturer -match "Dell") {
								$PackageList = Select-OSDLatestBIOSPackage -Packages @($PackageList)
							} elseif ($ComputerManufacturer -eq "Lenovo") {
								$ComputerDescription = Get-WmiObject -Class Win32_ComputerSystemProduct | Select-Object -ExpandProperty Version
								# Preserve the full match list so the fallback can use it if the model-name filter
								# below returns nothing. The previous code re-sorted the already-nulled $PackageList,
								# so the fallback never actually recovered a package and the run bailed out with exit 1.
								$LenovoModelMatches = $PackageList
								# Attempt to find exact model match for Lenovo models which overlap model types
								$PackageList = $LenovoModelMatches | Where-object {
									($_.Name -like "*$ComputerDescription") -and ($_.Manufacturer -match $ComputerManufacturer)
								} | Sort-Object -Property @{ Expression = { ConvertTo-PackageSourceDate -Value $_.SourceDate } } -Descending | Select-Object -First 1
								
								If ($null -eq $PackageList) {
									# Fall back to select the latest model type match if no model name match is found
									$PackageList = $LenovoModelMatches | Sort-Object -Property @{ Expression = { ConvertTo-PackageSourceDate -Value $_.SourceDate } } -Descending | Select-Object -First 1
								}
							} elseif ($ComputerManufacturer -match "Hewlett-Packard|HP") {
								# Version, not SCCM creation time, determines the newest HP BIOS.
								$PackageList = Select-OSDLatestBIOSPackage -Packages @($PackageList)

							} elseif ($ComputerManufacturer -match "Microsoft") {
								$PackageList = $PackageList | Sort-Object -Property @{ Expression = { ConvertTo-PackageSourceDate -Value $_.SourceDate } } -Descending | Select-Object -First 1
							}
							# Normalise to an array so .Count and [0] indexing behave predictably after the
							# Select-Object -First 1 reductions above collapse $PackageList to a scalar.
							$PackageList = @($PackageList | Where-Object { $null -ne $_ })
							if ($PackageList.Count -eq 1) {
								# Check if BIOS package is newer than currently installed
								if ($ComputerManufacturer -match "Dell") {
									Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -ComputerManufacturer $ComputerManufacturer
								} elseif ($ComputerManufacturer -match "Lenovo") {
									Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -AvailableBIOSReleaseDate $(($PackageList[0].PackageDescription).Split(":")[2]).Trimend(")") -ComputerManufacturer $ComputerManufacturer
								} elseif ($ComputerManufacturer -match "Hewlett-Packard|HP") {
									Compare-BIOSVersion -AvailableBIOSVersion $PackageList[0].Version -ComputerManufacturer $ComputerManufacturer
								} elseif ($ComputerManufacturer -match "Microsoft") {
									$NewBIOSAvailable = $true
								}
								
								if ($Script:PSCmdlet.ParameterSetName -notlike "Debug") {
									# Force download re-applies the matching package even when the version already matches
									if (($TSEnvironment.Value("NewBIOSAvailable") -ne $true) -and ($Script:ForceBIOSDownload -eq $true) -and (-not $Script:CandidateIsOlder)) {
										Write-CMLogEntry -Value "Force BIOS download enabled -- installed version already matches $($PackageList[0].Version); downloading and flagging the package for re-application (e.g. Dell recovery image recreation)" -Severity 2
										$TSEnvironment.Value("NewBIOSAvailable") = $true
									}
									if ($TSEnvironment.Value("NewBIOSAvailable") -eq $true) {
										$TSEnvironment.Value('OSDBIOSExpectedVersion') = [string]$PackageList[0].Version
										if ($PackageList[0].Description -notmatch 'Models included:\s*([A-Za-z0-9,;\s]+)') { throw 'Selected BIOS package has no recognizable platform scope.' }
										$TSEnvironment.Value('OSDBIOSPlatformIds') = $Matches[1].Trim()
										$DownloadInvocation = Invoke-CMDownloadContent -PackageID $($PackageList[0].PackageID) -DestinationLocationType Custom -DestinationVariableName "OSDBIOSPackage" -CustomLocationPath "%_SMSTSMDataPath%\BIOSPackage"

										try {
											# Check for successful package download
											if ($DownloadInvocation -eq 0) {
												Write-CMLogEntry -Value "BIOS update package content downloaded successfully. Package located in: $($TSEnvironment.Value('OSDBIOSPackage01'))" -Severity 1
											} else {
												Write-CMLogEntry -Value "BIOS package content download process returned an unhandled exit code: $($DownloadInvocation)" -Severity 3; exit 13
											}
										} catch [System.Exception] {
											Write-CMLogEntry -Value "An error occurred while applying BIOS (multiple package match). Error message: $($_.Exception.Message)" -Severity 3; exit 15
										}
									} else {
										Write-CMLogEntry -Value "BIOS is already up to date with the latest $($PackageList[0].Version) version" -Severity 1
									}
								} else {
									if ($Script:ForceBIOSDownload -eq $true) {
										Write-CMLogEntry -Value "Task sequence engine would have been instructed to download package ID $($PackageList[0].PackageID) to %_SMSTSMDataPath%\BIOSPackage (Force BIOS download enabled)" -Severity 1
									} else {
										Write-CMLogEntry -Value "Task sequence engine would have been instructed to download package ID $($PackageList[0].PackageID) to %_SMSTSMDataPath%\BIOSPackage" -Severity 1
									}
								}
							} else {
								Write-CMLogEntry -Value "Unable to determine a matching BIOS package from list since an unsupported count was returned from package list, bailing out" -Severity 2; exit 1
							}
						} else {
							Write-CMLogEntry -Value "Empty BIOS package list detected, bailing out" -Severity 1
						}
					} else {
						Write-CMLogEntry -Value "BIOS package list returned from web service did not contain any objects matching the computer model and manufacturer, bailing out" -Severity 1
					}
				} else {
					Write-CMLogEntry -Value "This script is supported on Dell, Lenovo and HP systems only at this point, bailing out" -Severity 1
				}
			}
		}
	}
	
	Write-CMLogEntry -Value "[ApplyBIOSPackage]: Apply BIOS Package process initiated" -Severity 1
	Write-CMLogEntry -Value " - Script version: 3.0.9" -Severity 1
	if ($PSCmdLet.ParameterSetName -like "Debug") {
		Write-CMLogEntry -Value " - Apply BIOS package process initiated in debug mode" -Severity 1
	}
	Write-CMLogEntry -Value " - Apply BIOS package deployment type: $($PSCmdLet.ParameterSetName)" -Severity 1
	Write-CMLogEntry -Value " - Apply BIOS package operational mode: $($OperationalMode)" -Severity 1
	Write-CMLogEntry -Value " - Endpoint: '$($Endpoint)' | Filter: '$($Filter)'" -Severity 1

	# Determine effective BIOS force-download mode. When enabled, the matching BIOS package is
	# downloaded and flagged for flashing (NewBIOSAvailable=true) even if the installed version
	# already matches -- used to recreate Dell BIOS recovery images after OSD/SSD replacement
	# (MSEndpointMgr/ModernBIOSManagement#31). Opt-in only: the -ForceDownload switch, or the
	# SMSTSForceBIOSDownload task sequence variable ('True'/'1'/'Yes').
	$Script:ForceBIOSDownload = $false
	if ($ForceDownload.IsPresent) { $Script:ForceBIOSDownload = $true }
	if ($PSCmdLet.ParameterSetName -notlike "Debug") {
		$ForceTSValue = $TSEnvironment.Value("SMSTSForceBIOSDownload")
		if (-not [string]::IsNullOrEmpty($ForceTSValue) -and $ForceTSValue -match '^(?i:true|1|yes)$') {
			$Script:ForceBIOSDownload = $true
		}
	}
	if ($Script:ForceBIOSDownload -eq $true) {
		Write-CMLogEntry -Value " - Force BIOS download: ENABLED -- BIOS package will be downloaded even if the installed version matches" -Severity 2
	} else {
		Write-CMLogEntry -Value " - Force BIOS download: disabled (default)" -Severity 1
	}
	
	# Set script error preference variable
	$ErrorActionPreference = "Stop"
	
	try {
		Write-CMLogEntry -Value "[PrerequisiteChecker]: Starting environment prerequisite checker" -Severity 1
		
		# Determine the deployment type mode for driver package installation
		Get-DeploymentType
		
		# Determine if running on supported computer system type
		Get-ComputerSystemType
		
		# Determine computer manufacturer, model, SystemSKU and FallbackSKU
		$ComputerData = Get-ComputerData
		
		# Validate required computer details have successfully been gathered from WMI
		Test-ComputerDetails -InputObject $ComputerData
		
		# Determine the computer detection method to be used for matching against driver packages
		$ComputerDetectionMethod = Set-ComputerDetectionMethod
		
		Write-CMLogEntry -Value "[PrerequisiteChecker]: Completed environment prerequisite checker" -Severity 1
		
		if ($Script:PSCmdLet.ParameterSetName -notlike "XMLPackage") {
			Write-CMLogEntry -Value "[AdminService]: Starting AdminService endpoint phase" -Severity 1
			
			# Detect AdminService endpoint type
			Write-CMLogEntry -Value "- Detecting AdminService endpoint type" -Severity 1
			Get-AdminServiceEndpointType
			
			# Determine if required values to connect to AdminService are provided
			Test-AdminServiceData
			
			# Determine the AdminService endpoint URL based on endpoint type
			Write-CMLogEntry -Value "- Detecting AdminService URL" -Severity 1
			Set-AdminServiceEndpointURL
			
			# Construct PSCredential object for AdminService authentication, this is required for both endpoint types
			Write-CMLogEntry -Value "- Constructing AdminService authentication" -Severity 1
			Get-AuthCredential
			
			# Attempt to retrieve an authentication token for external AdminService endpoint connectivity
			# This will only execute when the endpoint type has been detected as External, which means that authentication is needed against the Cloud Management Gateway
			if ($Script:AdminServiceEndpointType -like "External") {
				Get-AuthToken
			}
			
			Write-CMLogEntry -Value "[AdminService]: Completed AdminService endpoint phase" -Severity 1
		}
		Write-CMLogEntry -Value "[BIOSPackage]: Starting BIOS package retrieval using method: $($Script:PackageSource)" -Severity 1
		
		# Retrieve available BIOS packages from admin service
		$BIOSPackages = Get-BIOSPackages
		
		# Get existing BIOS version
		$CurrentBIOSVersion = (Get-WmiObject -Class Win32_BIOS | Select-Object -ExpandProperty SMBIOSBIOSVersion).Trim()
		Write-CMLogEntry -Value "Current BIOS version determined as: $($CurrentBIOSVersion)" -Severity 1
		$ComputerData = $ComputerData | Select-Object -first 1
		
		# Determine if a newer BIOS release is available
		Get-BIOSUpdate -InputObject $ComputerData
		Write-CMLogEntry -Value "[BIOSPackage]: Completed BIOS package matching phase" -Severity 1
		Write-CMLogEntry -Value "[BIOSPackageValidation]: Completed BIOS package validation phase" -Severity 1
		
	} catch [System.Exception] {
		Write-CMLogEntry -Value "[BIOSPackage]: BIOS detection process failed, please refer to previous error or warning messages" -Severity 3
		
		# Main try-catch block was triggered, this should cause the script to fail with exit code 1
		exit 1
	}
}
End {
	if ($PSCmdLet.ParameterSetName -notlike "Debug") {
		# Reset OSDDownloadContent.exe dependant variables for further use of the task sequence step
		Invoke-CMResetDownloadContentVariables
	}
	
	# Write final output to log file
	Write-CMLogEntry -Value "[ApplyBIOSPackage]: Completed Apply BIOS Package process" -Severity 1
}
