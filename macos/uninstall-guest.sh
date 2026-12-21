#!/bin/zsh
set -euo pipefail

UID_NUM="$(id -u)"
LA_DIR="$HOME/Library/LaunchAgents"
APP_DIR="$HOME/Applications"

for label in local.wsm.wacos-bridge local.wsm.wacos-dock-bridge local.wsm.notification-bridge.login; do
    plist="$LA_DIR/$label.plist"
    if [[ -f "$plist" ]]; then
        launchctl bootout "gui/$UID_NUM" "$plist" 2>/dev/null || true
        rm -f "$plist"
        echo "[OK] Removed $plist"
    fi
done

rm -rf "$APP_DIR/WacOS WSM Bridge.app" "$APP_DIR/WSM Dock Bridge.app" "$APP_DIR/WSM Notification Bridge.app"
echo "[OK] WacOS <-> WSM macOS guest bridge uninstalled."
