#!/bin/zsh
set -euo pipefail

# WacOS <-> WSM Compatibility Layer — Unified macOS Guest Installer
# Installs a single unified app:
#   ~/Applications/WacOS WSM Bridge.app (+ LaunchAgent local.wsm.wacos-bridge)
# which handles both Dock/Window bridging AND Notification forwarding,
# and automatically prompts for Accessibility + Full Disk Access on launch.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/Applications"
LA_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

mkdir -p "$APP_DIR" "$LA_DIR" "$HOME/Library/Caches/WSM/DockBridge" "$HOME/Library/Caches/WSM/notifications"
chmod 700 "$HOME/Library/Caches/WSM/DockBridge" "$HOME/Library/Caches/WSM/notifications"

# Clean up legacy two-app split if present
for old_label in local.wsm.wacos-dock-bridge local.wsm.notification-bridge.login; do
    old_plist="$LA_DIR/$old_label.plist"
    if [[ -f "$old_plist" ]]; then
        launchctl bootout "gui/$UID_NUM" "$old_plist" 2>/dev/null || true
        rm -f "$old_plist"
    fi
done
rm -rf "$APP_DIR/WSM Dock Bridge.app" "$APP_DIR/WSM Notification Bridge.app"

APP_BUNDLE="$APP_DIR/WacOS WSM Bridge.app"

if [[ -d "$SCRIPT_DIR/WacOS WSM Bridge.app" ]]; then
    echo "[1/2] Installing pre-compiled WacOS WSM Bridge.app..."
    rm -rf "$APP_BUNDLE"
    cp -R "$SCRIPT_DIR/WacOS WSM Bridge.app" "$APP_BUNDLE"
else
    echo "[1/2] Building unified WacOS WSM Bridge.app..."
    if ! command -v clang >/dev/null 2>&1; then
        echo "[ERROR] clang not found. Install Xcode Command Line Tools (xcode-select --install) or use the pre-compiled macOS release archive." >&2
        exit 1
    fi
    rm -rf "$APP_BUNDLE"
    mkdir -p "$APP_BUNDLE/Contents/MacOS"
    clang -O2 -fobjc-arc \
        -framework Cocoa -framework ApplicationServices -lsqlite3 \
        "$SCRIPT_DIR/wacos_wsm_bridge.m" \
        -o "$APP_BUNDLE/Contents/MacOS/WacOSWSMBridge"
    chmod +x "$APP_BUNDLE/Contents/MacOS/WacOSWSMBridge"

    cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.wsm.wacos-bridge</string>
  <key>CFBundleName</key><string>WacOS WSM Bridge</string>
  <key>CFBundleDisplayName</key><string>WacOS WSM Bridge</string>
  <key>CFBundleExecutable</key><string>WacOSWSMBridge</string>
  <key>CFBundleVersion</key><string>3.0.0</string>
  <key>CFBundleShortVersionString</key><string>3.0.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
    codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || true
fi

echo "[2/2] Installing & starting LaunchAgent (local.wsm.wacos-bridge)..."
PLIST="$LA_DIR/local.wsm.wacos-bridge.plist"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.wsm.wacos-bridge</string>
  <key>ProgramArguments</key><array><string>$APP_BUNDLE/Contents/MacOS/WacOSWSMBridge</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
chmod 600 "$PLIST"

launchctl bootout "gui/$UID_NUM" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"

echo ""
echo "[OK] Unified WacOS WSM Bridge.app installed and running."
echo "When launched, it will automatically prompt for Accessibility and Full Disk Access if not already granted."
