# Architecture & Bridge Protocols

This document summarizes how the Windows host (WacOS + WSM) and the macOS guest communicate.

## 1. Notification & Appearance Sync (`windows/receive-wsm-notifications.ps1`)
- **macOS → Windows notifications:**
  - `WSM Notification Bridge.app` (compiled from `macos/notification_bridge.js` via `osacompile -l JavaScript -s`) runs as an `LSUIElement` LaunchAgent (`local.wsm.notification-bridge.login`).
  - Every 3 seconds it queries `~/Library/Group Containers/group.com.apple.usernoted/db2/db` in read-only mode and writes `~/Library/Caches/WSM/notifications/snapshot.json`.
  - On Windows, `receive-wsm-notifications.ps1 -Watch` polls the snapshot over WSM's local SSH tunnel (`127.0.0.1:52222`), deduplicates via `wsm-notification-receipts.json`, posts native Windows toast notifications (`WSM.App.<bundleId>`), and wakes WacOS Notification Center by posting `RegisterWindowMessage("WacOS.WSM.NotificationReady.v1")` to `ShellNotificacoes`.
- **Windows → macOS Dark/Light appearance sync:**
  - Watches `HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme` and invokes `wsm-guest-appearance.rb` over SSH to call `SkyLight`'s `SLSSetAppearanceThemeNotifying` inside the macOS guest.

## 2. Dock Bridge (`macos/wacos_dock_bridge.m`)
- Compiled with `clang -O2 -fobjc-arc -framework Cocoa -framework ApplicationServices` into `~/Applications/WSM Dock Bridge.app`.
- Runs as a persistent `Aqua` LaunchAgent (`local.wsm.wacos-dock-bridge`) and bridges native macOS application menu/Dock commands to WSM's compositor (`WSM.WacOS.DockAction.v1` / `WSM.WacOS.MenuBridge.v1`).

## 3. WSM Integration API (`/api/settings/integration`)
- Served by `wsmd.exe` on `http://127.0.0.1:17421/api/settings/integration` (`protocol: 1`).
- Detects WacOS shell presence via `FindWindowW` (`ShellBarra`, `ShellDockIcones`, `ShellDockFundo`) and persists `mode` (`auto|windows|wacos`), `menu`, and `dock` settings to `%LOCALAPPDATA%\Programs\WSM\runtime\config\integration.ini`.

## 4. Fullscreen & Global Menu Bar Window Properties
- `WSM.WacOS.Fullscreen.v1`: HWND property set by WSM's compositor on fullscreen Mac app windows so WacOS Spaces and smart-hiding menu bar integrate cleanly.
- `kScreenAnchoredMenuStyle` (`1u << 8` in `wsm-proto/include/wsm/protocol.hpp`): Marks docked WSM global menu bar strips distinctly from Mac-mode scaled windows (`1u << 7`).
