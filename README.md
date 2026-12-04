# Driver & BIOS Manager

PowerShell automation for driver and BIOS packages with Configuration Manager (SCCM). HP is implemented. Dell is prepared but disabled.

## What it does

- **Build** (`Scripts/Build/Start-OSDPackageBuild.ps1`): reads the HP driver pack catalog, creates driver and BIOS packages in ConfigMgr and distributes them. New versions go to new source folders. Supports `-WhatIf`.
- **Task sequence** (`Scripts/TaskSequence`): applies the driver package, downloads the BIOS package and runs the HP BIOS update.
- **BIOS safety**: no downgrade, no automatic restart, minimum battery level, BitLocker suspended for the restart, update policy in JSON.

## Requirements

- Windows PowerShell 5.1, 64-bit
- ConfigMgr console and admin rights for the build
- HP Client Management Script Library (HPCMSL) 1.9.0. Install it from the PowerShell Gallery into `Modules/HP` (this folder is not in the repo).

## Configure

Edit `Config/BuildConfig.json`. All values in the file are examples: site server, site code, share path, distribution point group, console folders and models.

## Run

```powershell
.\Scripts\Build\Start-OSDPackageBuild.ps1 -WhatIf
.\Scripts\Build\Start-OSDPackageBuild.ps1 -PackageType Drivers
```

Start with `-WhatIf`. It reads HP and ConfigMgr data and writes only local logs.
