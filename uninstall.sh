#!/bin/bash
# Uninstall cron-monitor
set -e

PLIST_NAME="com.cron-monitor.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/${PLIST_NAME}.plist"
BINARY="${HOME}/.local/bin/cron-monitor"

echo "Stopping cron-monitor..."
launchctl unload "$PLIST_PATH" 2>/dev/null || true

if [ -f "$PLIST_PATH" ]; then
    rm "$PLIST_PATH"
    echo "Removed LaunchAgent plist."
fi

if [ -f "$BINARY" ]; then
    rm "$BINARY"
    echo "Removed binary."
fi

echo "cron-monitor uninstalled."
