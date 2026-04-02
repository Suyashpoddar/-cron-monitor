#!/bin/bash
# Install cron-monitor as a login item via launchd
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="${HOME}/.local/bin"
BINARY="${INSTALL_DIR}/cron-monitor"
PLIST_NAME="com.cron-monitor.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/${PLIST_NAME}.plist"

# Compile
echo "Compiling..."
swiftc -O -o "${SCRIPT_DIR}/cron-monitor" "${SCRIPT_DIR}/main.swift" -framework Cocoa || {
    echo "Error: compilation failed. Ensure Xcode Command Line Tools are installed:"
    echo "  xcode-select --install"
    exit 1
}

# Install binary
mkdir -p "$INSTALL_DIR"
cp "${SCRIPT_DIR}/cron-monitor" "$BINARY"
chmod +x "$BINARY"

# Unload old/legacy versions if running
launchctl unload "$PLIST_PATH" 2>/dev/null || true
for legacy in "$HOME/Library/LaunchAgents"/com.*.cron-monitor.plist; do
    [ -f "$legacy" ] && [ "$legacy" != "$PLIST_PATH" ] && {
        launchctl unload "$legacy" 2>/dev/null || true
        rm -f "$legacy"
        echo "Removed legacy plist: $(basename "$legacy")"
    }
done

# Write LaunchAgent plist
cat > "$PLIST_PATH" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${PLIST_NAME}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BINARY}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/cron-monitor.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/cron-monitor.err.log</string>
</dict>
</plist>
EOF

# Load and start
launchctl load "$PLIST_PATH"

echo ""
echo "cron-monitor installed and running."
echo "  Binary: $BINARY"
echo "  LaunchAgent: $PLIST_PATH"
echo "  Logs: /tmp/cron-monitor.log"
echo ""
echo "It will auto-start on login."
echo "To uninstall: ./uninstall.sh"
