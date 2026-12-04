# Driver & BIOS Manager

> **Status: under active development.** This project is not yet stable. Behavior and configuration may change between commits. Validate it in a test environment before any production use.

PowerShell automation for driver and BIOS packages with Configuration Manager (SCCM).

| Vendor | Status |
|---|---|
| HP | Implemented and used in production |
| Dell | Implemented, disabled by default, not tested yet |

Intune is not supported yet.

## What it does

- **Build** (`Scripts/Build/Start-OSDPackageBuild.ps1`): reads the HP driver pack catalog, creates driver and BIOS packages in ConfigMgr and distributes them. New versions go to new source folders. Supports `-WhatIf`.
- **Task sequence** (`Scripts/TaskSequence`): applies the driver package, downloads the BIOS package and runs the HP BIOS update.
- **BIOS safety**: no downgrade, no automatic restart, minimum battery level, BitLocker suspended for the restart, update policy in JSON.

## Requirements

- Windows PowerShell 5.1, 64-bit
- ConfigMgr console and admin rights for the build
- HP Client Management Script Library (HPCMSL) 1.9.0. Install it with `.\Scripts\Install-HPModules.ps1`, which downloads it from the PowerShell Gallery into `Modules/HP`. HP's license does not allow redistribution, so it is not in this repo.

## Configure

Edit `Config/BuildConfig.json`. All values in the file are examples: site server, site code, share path, distribution point group, console folders and models.

## Run

```powershell
.\Scripts\Build\Start-OSDPackageBuild.ps1 -WhatIf
.\Scripts\Build\Start-OSDPackageBuild.ps1 -PackageType Drivers
```

Start with `-WhatIf`. It reads HP and ConfigMgr data and writes only local logs.

## Credits

The task sequence scripts `Invoke-CMApplyDriverPackage.ps1` and `Invoke-CMDownloadBIOSPackage.ps1` are based on [Modern Driver Management](https://github.com/MSEndpointMgr/ModernDriverManagement) and [Modern BIOS Management](https://github.com/MSEndpointMgr/ModernBIOSManagement) by Nickolaj Andersen and Maurice Daly (MSEndpointMgr). Both projects use the MIT License. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The package build and the HP BIOS update logic are my own work.
