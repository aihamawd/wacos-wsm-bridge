#!/bin/zsh
set -euo pipefail

# WacOS <-> WSM Compatibility Layer — macOS Guest Installer
# Installs:
#   1. ~/Applications/WSM Dock Bridge.app      (+ LaunchAgent local.wsm.wacos-dock-bridge)
#   2. ~/Applications/WSM Notification Bridge.app (+ LaunchAgent local.wsm.notification-bridge.login)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/Applications"
LA_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

mkdir -p "$APP_DIR" "$LA_DIR" "$HOME/Library/Caches/WSM/notifications"

echo "[1/3] Building WSM Dock Bridge.app..."
if ! command -v clang >/dev/null 2>&1; then
    echo "[ERROR] clang not found. Install Xcode Command Line Tools (xcode-select --install) and re-run." >&2
    exit 1
fi

DOCK_APP="$APP_DIR/WSM Dock Bridge.app"
mkdir -p "$DOCK_APP/Contents/MacOS"
clang -O2 -fobjc-arc \
    -framework Cocoa -framework ApplicationServices \
    "$SCRIPT_DIR/wacos_dock_bridge.m" \
    -o "$DOCK_APP/Contents/MacOS/WSMDockBridge"
chmod +x "$DOCK_APP/Contents/MacOS/WSMDockBridge"

cat > "$DOCK_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.wsm.wacos-dock-bridge</string>
  <key>CFBundleName</key><string>WSM Dock Bridge</string>
  <key>CFBundleExecutable</key><string>WSMDockBridge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF

echo "[2/3] Building WSM Notification Bridge.app..."
NOTIF_APP="$APP_DIR/WSM Notification Bridge.app"
rm -rf "$NOTIF_APP"
osacompile -l JavaScript -s -o "$NOTIF_APP" "$SCRIPT_DIR/notification_bridge.js"
/usr/libexec/PlistBuddy -c "Add :LSUIElement bool true" "$NOTIF_APP/Contents/Info.plist" 2>/dev/null || \
/usr/libexec/PlistBuddy -c "Set :LSUIElement true" "$NOTIF_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.wsm.notification-bridge" "$NOTIF_APP/Contents/Info.plist" 2>/dev/null || \
/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string local.wsm.notification-bridge" "$NOTIF_APP/Contents/Info.plist"

echo "[3/3] Installing & starting LaunchAgents..."
DOCK_PLIST="$LA_DIR/local.wsm.wacos-dock-bridge.plist"
cat > "$DOCK_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.wsm.wacos-dock-bridge</string>
  <key>ProgramArguments</key><array><string>$DOCK_APP/Contents/MacOS/WSMDockBridge</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
chmod 600 "$DOCK_PLIST"

NOTIF_PLIST="$LA_DIR/local.wsm.notification-bridge.login.plist"
cat > "$NOTIF_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.wsm.notification-bridge.login</string>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/open</string><string>-g</string>
    <string>$NOTIF_APP</string>
  </array>
</dict></plist>
EOF
chmod 600 "$NOTIF_PLIST"

launchctl bootout "gui/$UID_NUM" "$DOCK_PLIST" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM" "$NOTIF_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$DOCK_PLIST"
launchctl bootstrap "gui/$UID_NUM" "$NOTIF_PLIST"

echo ""
echo "[OK] macOS guest bridge installed and running."
echo "Note: For full notification forwarding, grant Full Disk Access to:"
echo "  $NOTIF_APP"
echo "in System Settings > Privacy & Security > Full Disk Access."
