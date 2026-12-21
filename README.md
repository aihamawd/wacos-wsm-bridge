# WacOS ↔ WSM Compatibility Layer

A clean, standalone compatibility bridge connecting **[WacOS](https://gitlab.com/theosouza/wacos)** (macOS desktop shell for Windows 11) with **[WSM — Windows Subsystem for macOS](https://github.com/mxhm11cr/WSM)**.

It lets macOS apps running inside WSM feel native inside WacOS—with unified global menu bar docking, Dock action & menu bridging, live macOS → WacOS notification forwarding, automatic Dark/Light appearance sync, seamless macOS `$HOME` drive mounting (`W:\`), and optional Windhawk theme-aware corner radius syncing.

> **Compatibility Note:** This compatibility layer has **only been tested on the C++ version of WacOS** (pre-Rust builds). Compatibility with newer Rust-based WacOS builds is untested.

---

## Features

| Integration | Side | Description |
|---|---|---|
| **Global Menu Bar Docking** | WSM + WacOS | Docks the focused macOS app's menu bar directly into WacOS's global menu bar (`ShellBarra`) with transparent background keying. |
| **Unified macOS Bridge App** | macOS Guest | Single **`WacOS WSM Bridge.app`** combining Dock menu & window placement bridging with native `libsqlite3` macOS → WacOS notification forwarding. Automatically prompts for **Accessibility** and **Full Disk Access** on launch. |
| **Dark / Light Appearance Sync** | Windows → macOS | Automatically mirrors Windows/WacOS Dark & Light mode inside the macOS guest via SkyLight (`wsm-guest-appearance.rb`). |
| **macOS Home Drive (`W:\`)** | Windows | Mounts the macOS guest's `$HOME` directory onto `W:\` via SSHFS-Win with automatic reconnect so WacOS Finder and Windows apps share files natively. |
| **Windhawk Theme Corners *(Optional)*** | Windows | Syncs Windhawk's `custom-corner-radius` mod (`Tahoe 26`, `Golden Gate 16`, `Sequoia 12`, `Leopard 4`) with your active WacOS theme. |

---

## Easy Install (Pre-Compiled Releases)

Download the latest release from **[Releases](https://github.com/aihamawd/wacos-wsm-bridge/releases/latest)**:

### 1. Windows Host — Setup Wizard (No Manual File Moving)
1. Download and run **`WacOS-WSM-Bridge-Setup-v3.0.0.exe`**.
2. Follow the wizard to automatically:
   - Detect and **auto-install missing Windows prerequisites** (**OpenSSH Client**, **WinFsp**, **SSHFS-Win**) via `winget` with automatic GitHub MSI fallback (zero UAC prompt if already installed).
   - Stop any running WSM processes, back up existing `bin\`, and install **WSM v3.0** binaries & UI into `%LOCALAPPDATA%\Programs\WSM`.
   - Install and configure the Windows bridge scripts, pinned SSH config, and silent user-logon Scheduled Tasks.
   - Optionally deploy the **pre-compiled `WacOS WSM Bridge.app`** into your running macOS guest over SSH in one click (**no Xcode Command Line Tools required**).
   - Create Start Menu shortcuts (**WSM Manager**, **Health Check**, **Uninstall**) and register a clean **Windows Uninstaller** in Settings > Installed Apps.

*(Silent CLI install is also supported: `WacOS-WSM-Bridge-Setup-v3.0.0.exe /S` or `/S /DIR="C:\Path\To\WSM"`.)*

### 2. macOS Guest — Single Unified App
1. Download and extract **`wacos-wsm-bridge-macos-v3.0.0.tar.gz`** inside your macOS guest:
   ```zsh
   tar -xzf wacos-wsm-bridge-macos-v3.0.0.tar.gz
   ./install-guest.sh
   ```
   *(Or double-click `WacOS WSM Bridge.app` directly.)*
2. When **`WacOS WSM Bridge.app`** runs, it automatically checks and prompts for all required permissions:
   - **Accessibility** (Dock menus & window placement)
   - **Full Disk Access** (macOS notification forwarding)
   
   Click **Open System Settings** in the prompt and toggle **WacOS WSM Bridge** ON. Once enabled, it activates silently in the background.

---

## Building / Installing From Source

### Windows Host (PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Install-WacOS-WSM-Bridge.ps1 -InstallGuest
```
To build the standalone Windows Setup Wizard `.exe` from source:
```powershell
powershell -ExecutionPolicy Bypass -File .\installer\Build-SetupWizard.ps1
```

### macOS Guest (Inside macOS Terminal, requires Xcode CLI Tools)
```zsh
chmod +x ./macos/install-guest.sh
./macos/install-guest.sh
```

### Optional: Windhawk Corner Radius Theme Sync (Administrator PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Enable-WindhawkThemeSync.ps1
```

---

## Verification & Uninstall

- **Health Check:** Run **Start Menu → WacOS-WSM Bridge → Health Check**, or:
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\windows\Test-WacOS-WSM-Bridge.ps1
  ```
- **Uninstall Windows Bridge:** Uninstall **WacOS <-> WSM Compatibility Layer** from Windows **Settings → Apps → Installed apps** (or run `.\windows\Uninstall-WacOS-WSM-Bridge.ps1`).
- **Uninstall macOS Bridge:** Run `./macos/uninstall-guest.sh` inside the macOS guest.

Neither uninstaller deletes your WSM macOS VM, macOS apps, or WacOS installation.

---

## Architecture & License

- See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for protocol and architecture details.
- MIT License — see [`LICENSE`](LICENSE).
