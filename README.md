# WacOS ↔ WSM Compatibility Layer

A clean, standalone compatibility bridge connecting **[WacOS](https://gitlab.com/theosouza/wacos)** (macOS desktop shell for Windows 11) with **[WSM — Windows Subsystem for macOS](https://github.com/mxhm11cr/WSM)**.

It lets macOS apps running inside WSM feel native inside WacOS—with unified global menu bar docking, Dock action & menu bridging, live macOS → WacOS notification forwarding, automatic Dark/Light appearance sync, seamless macOS `$HOME` drive mounting (`W:\`), and optional Windhawk theme-aware corner radius syncing.

---

## Features

| Integration | Side | Description |
|---|---|---|
| **Global Menu Bar Docking** | WSM + WacOS | Docks the focused macOS app's menu bar directly into WacOS's global menu bar (`ShellBarra`) with transparent background keying. |
| **Dock Menu & Action Bridge** | macOS + Windows | `WSM Dock Bridge.app` (`wacos_dock_bridge.m`) bridges native macOS app menus and Dock actions into the WacOS Dock. |
| **Notification Forwarding** | macOS → Windows | `WSM Notification Bridge.app` streams macOS `usernoted` notifications to Windows toasts and wakes WacOS Notification Center (`ShellNotificacoes`). |
| **Dark / Light Appearance Sync** | Windows → macOS | Automatically mirrors Windows/WacOS Dark & Light mode inside the macOS guest via SkyLight (`wsm-guest-appearance.rb`). |
| **macOS Home Drive (`W:\`)** | Windows | Mounts the macOS guest's `$HOME` directory onto `W:\` via SSHFS-Win with automatic reconnect so WacOS Finder and Windows apps share files natively. |
| **Windhawk Theme Corners *(Optional)*** | Windows | Syncs Windhawk's `custom-corner-radius` mod (`Tahoe 26`, `Golden Gate 16`, `Sequoia 12`, `Leopard 4`) with your active WacOS theme. |

---

## Prerequisites

### Windows Host
- **Windows 11** with **WacOS** installed and running (`WacOSShell.exe`).
- **WSM (Windows Subsystem for macOS)** installed with a working macOS runtime (`%LOCALAPPDATA%\Programs\WSM`).
- Built-in Windows OpenSSH client (`ssh.exe`, `scp.exe`, `ssh-keyscan.exe`).
- *(Optional, for `W:\` macOS Home Drive)* **[WinFsp](https://winfsp.dev/)** + **[SSHFS-Win](https://github.com/winfsp/sshfs-win/releases)**.
- *(Optional, for Windows app corner sync)* **[Windhawk](https://windhawk.net/)** with the `custom-corner-radius` mod installed.

### macOS Guest (inside WSM)
- **Xcode Command Line Tools** (`xcode-select --install`) so `clang` can compile `WSM Dock Bridge.app`.
- **Full Disk Access** granted to `~/Applications/WSM Notification Bridge.app` (for reading `usernoted` notifications).

---

## Quick Start (One-Command Setup for Both Sides)

1. Start **WSM** and make sure your macOS guest is running.
2. Open **PowerShell** in this repository folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Install-WacOS-WSM-Bridge.ps1 -InstallGuest
```

This single command automatically:
- Installs the Windows host notification & appearance bridge (`receive-wsm-notifications.ps1`, `wsm-guest-appearance.rb`).
- Generates a pinned SSH config (`ssh_config` + `wsm-known-hosts`) targeting your local WSM VM (`127.0.0.1:52222`).
- Registers silent user-logon Scheduled Tasks (`WacOS-WSM-NotificationBridge` and, if SSHFS-Win is installed, `WacOS-WSM-HomeDrive`).
- Uploads and runs `macos/install-guest.sh` inside your macOS guest over SSH to compile and start both macOS LaunchAgents.

3. **Grant Notification Permission (macOS guest, one-time):**
   - Open **System Settings > Privacy & Security > Full Disk Access** inside macOS.
   - Click **+** and add `~/Applications/WSM Notification Bridge.app`.

4. **Verify Everything:**
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Test-WacOS-WSM-Bridge.ps1
```

---

## Manual Setup

### Windows Side Only
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Install-WacOS-WSM-Bridge.ps1
```
Optional flags:
- `-WsmRoot "C:\Path\To\WSM"` — custom WSM install folder (default: `%LOCALAPPDATA%\Programs\WSM`).
- `-SshPort 52222` — custom WSM guest SSH port.
- `-GuestUser wsm` — custom macOS guest username.
- `-DriveLetter W:` — custom drive letter for macOS `$HOME`.
- `-SkipHomeDrive` — skip SSHFS-Win home drive mount.

### macOS Side Only (Inside macOS Guest Terminal)
Copy the `macos/` folder into your macOS guest and run:
```zsh
chmod +x ./macos/install-guest.sh
./macos/install-guest.sh
```

### Optional: Windhawk Corner Radius Theme Sync (Administrator PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Enable-WindhawkThemeSync.ps1
```
Grants your user account scoped `SetValue` access on only `HKLM\SOFTWARE\Windhawk\Engine\Mods\custom-corner-radius` so WacOS theme changes update Windows app corners automatically.

---

## Uninstall

### Windows Host
```powershell
powershell -ExecutionPolicy Bypass -File .\windows\Uninstall-WacOS-WSM-Bridge.ps1
```
### macOS Guest
```zsh
./macos/uninstall-guest.sh
```
Neither uninstaller deletes your WSM macOS VM, apps, or WacOS installation.

---

## Troubleshooting

- **`Test-WacOS-WSM-Bridge.ps1` reports `macOS guest SSH & LaunchAgents` failed:**
  Make sure your WSM macOS guest is awake (open any Mac app or WSM Manager), then re-run `Install-WacOS-WSM-Bridge.ps1 -InstallGuest`.
- **Notifications don't appear in WacOS Notification Center:**
  Confirm `~/Applications/WSM Notification Bridge.app` is enabled in macOS **System Settings > Privacy & Security > Full Disk Access** and check `~/Library/Caches/WSM/notifications/snapshot.json` inside the guest (`"state": "ready"`).
- **`W:\` drive not mounted:**
  Install **WinFsp** and **SSHFS-Win**, then run `Start-ScheduledTask -TaskName 'WacOS-WSM-HomeDrive'`.
- **Architecture & Protocol Details:**
  See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

---

## License

MIT License — see [`LICENSE`](LICENSE).
