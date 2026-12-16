# Darner Setup & Manager (Windows)

A Windows PowerShell 5.1-compatible setup, builder, updater, and launcher for building and running [Darner](https://git.gtahub.st/TrustNo1/Darner) from source on a new Windows 10/11 PC.

> **Note:** This repository contains only setup and management scripts — no game files, binaries, or proprietary SDK DLLs.

## Quick Start (Double-Click)

1. Download **`Darner.cmd`** and **`setup-darner.ps1`** into the same folder (or download the repo ZIP and extract it).
2. Double-click **`Darner.cmd`**.
3. Pick **`[2] Install / Full New-PC Setup`** on first run.

## Or Bootstrap from PowerShell (One-Liner)

```powershell
$d = "$env:LOCALAPPDATA\DarnerManager"; mkdir $d -Force | Out-Null; irm https://raw.githubusercontent.com/cadfan/darner-setup/main/setup-darner.ps1 -OutFile "$d\setup-darner.ps1"; irm https://raw.githubusercontent.com/cadfan/darner-setup/main/Darner.cmd -OutFile "$d\Darner.cmd"; & "$d\Darner.cmd"
```

## What `Install` Does

- Preflights 64-bit Windows, GPU(s), `winget`, and disk space.
- Auto-detects and extracts pre-downloaded game archives in `~/Downloads` (using fast Zip64-safe `tar.exe`) and deletes the `.zip` files once extracted files are verified (pass `-KeepZips` to keep them).
- Checks your installed NVIDIA driver and offers to download/install the latest WHQL GeForce Game Ready Driver if outdated.
- Installs build prerequisites idempotently:
  - Visual C++ 2015–2022 x64 Redistributable
  - Git for Windows
  - Visual Studio 2022 C++ Build Tools + Windows 10/11 SDK (`cl.exe` and `dxc.exe`)
  - Rust (`rustup`)
- Clones Darner and builds `target\release\darner.exe` (with compiled replacement shaders).
- Provisions runtime files beside `darner.exe`:
  - DirectX 12 Agility SDK (`D3D12\D3D12Core.dll`) from a local `darner.exe` or official Microsoft NuGet package
  - DLSS / FSR upscaler DLLs (`darner.exe get-dlss` / `get-fsr`)
  - NVIDIA 2048 MiB shader heap (`darner.exe nv-profile --mb 2048`)
- Installs `darner` into your User `PATH` and creates a `Darner` Desktop shortcut.

## CLI Commands (after Install)

```powershell
darner            # Open interactive menu
darner play       # Launch Darner
darner update     # Auto-update these scripts from GitHub + check NVIDIA driver + git pull + rebuild
darner compile    # Rebuild Darner from source
darner install    # Re-run full setup
darner driver     # Check / update NVIDIA GeForce Game Ready Driver
```
