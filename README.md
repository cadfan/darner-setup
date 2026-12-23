# Easy Darner Setup for Windows

This tool sets up everything you need to play on a brand-new Windows PC — **no coding or computer knowledge required**.

It automatically installs what's needed, unpacks your game files, checks for graphics driver updates, builds the latest official release of Darner, and puts a **Darner** icon right on your Desktop.

---

## Before You Start

1. **Make sure your game `.zip` files are in your `Downloads` folder** (or have their download links ready).
2. **Plug your monitor into your graphics card** (the lower horizontal ports on the back of the PC — not the ports near the USB plugs).

---

## Step 1: Open PowerShell (or Terminal)

1. Press the **Windows key** on your keyboard (or click the Start button).
2. Type **`PowerShell`**.
3. Click **Windows PowerShell** (it opens a dark command window — or blue on older Windows).

```text
  Start Menu -> type "PowerShell" -> click "Windows PowerShell"
```

---

## Step 2: Copy & Paste This One Command

Click the **copy** button on the box below, right-click inside the PowerShell window to paste it, and press **Enter**:

```powershell
$d = "$env:LOCALAPPDATA\DarnerManager"; mkdir $d -Force | Out-Null; irm https://raw.githubusercontent.com/cadfan/darner-setup/main/setup-darner.ps1 -OutFile "$d\setup-darner.ps1"; irm https://raw.githubusercontent.com/cadfan/darner-setup/main/Darner.cmd -OutFile "$d\Darner.cmd"; & "$d\Darner.cmd"
```

---

## Step 3: Run First-Time Setup

A menu will pop up like this:

```text
============================================================
  Darner Manager
============================================================

  [1] Play Darner
  [2] Install / Full New-PC Setup
  [3] Update Darner (Latest Release + NVIDIA Driver)
  [4] Compile / Rebuild from Source
  [5] Download Game Archives (Resumable)
  [6] Check / Update NVIDIA Driver
  [7] Preload Shaders (Faster First Load)
  [8] Install / Update XSEmu Launcher (+ Desktop Shortcut & Save Backup)
  [9] Launch XSEmu Launcher
  [M] Sync Saves Two-Way: Darner <-> XSEmu Runners (VODKA)
  [T] Build & Install Menyoo DX12 (Trainer + Co-Op) for VODKA
  [Q] Quit

Choose an option [1-9, M, T, Q]:
```

1. Type **`2`** and press **Enter**.
2. **If you haven't downloaded the `.zip` files yet**, setup will ask you to paste the download links — paste each link, press **Enter**, and press **Enter** again on a blank line when done. It downloads them automatically (with a progress bar and resume support).
3. Wait while it sets everything up (the first time takes **10–15 minutes** because it installs Microsoft's tools and builds Darner).
4. **If Windows asks "Do you want to allow this app to make changes?"**, click **Yes**.
5. **If it updates your NVIDIA graphics driver**, your screen may flicker black for a second — that is completely normal.
6. Once your `.zip` files are unpacked and verified, they are **deleted automatically** to save space on your SSD.

---

## Step 4: Play!

When setup finishes, you will have a **Darner** shortcut on your Desktop.

Whenever you want to play:
1. **Double-click the `Darner` icon on your Desktop.**
2. Type **`1`** and press **Enter**.

*(You can also open any terminal or press `Win + R` and type `darner play`.)*

---

## How to Update Later

- **This setup tool updates itself automatically** every time you open it — you never need to update it manually.
- **To update Darner to a newer release:** double-click **Darner** on your Desktop, type **`3`**, and press **Enter**.

---

## Quick Tips for Playing

- **First run (and first run after any Darner or NVIDIA driver update) will be very slow:** It has to compile shaders for your graphics card. Be patient and **wait until you are loaded into the game world**, then press **`Alt + F4`** to close the game cleanly so all the compiled shaders are saved. When you launch again, it will be much faster and smoother!
- **Plain grey screen after the intro logos?** That's normal — press **Enter** on your keyboard (or **Start / A** on a controller).
- **Want to change graphics or controller settings?** Press **`F1`** while in-game.
- **Have download links instead of already-downloaded `.zip` files?** Pick **`[5] Download Game Archives`** from the menu, paste the links, and it will download them into `Downloads` (and resume automatically if interrupted).

---

## Optional: XSEmu Launcher (VODKA & Other Runners)

Want to try other runners like **VODKA** (great for single-player FPS on 8 GB NVIDIA cards) alongside Darner?

1. Double-click **Darner** on your Desktop and press **`8`** to install **XSEmu Launcher**.
   - It downloads the official Windows release, puts an **XSEmu Launcher** shortcut on your Desktop, and automatically backs up your Darner saves.
2. Double-click **XSEmu Launcher** on your Desktop (or press **`9`** in the Darner menu).
3. Add your unpacked game folder, open **Runners**, and install **VODKA**.
4. Hit **Play** — XSEmu automatically brings your Darner saves over (and you can also press **`M`** in the Darner menu at any time for a **two-way save sync** between Darner and your XSEmu runners, with a full diff summary, one confirmation prompt, and automatic backups).

---

*This repository contains only open-source setup scripts — no game files, binaries, or proprietary DLLs.*
