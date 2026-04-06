#!/usr/bin/env bash
# Polls the Android device every second and pulls any new/updated
# screenshot or JSON tree straight to ~/Desktop/ss/ and ~/Desktop/screenstructure/.
#
# Usage:  bash tools/sync_to_desktop.sh [device-id]
# Default device: emulator-5554

DEVICE="${1:-emulator-5554}"
PKG="com.revrag.demo.revrag_monitoring_demo"
DEVICE_SS="$PKG/files/ss"
DEVICE_TREE="$PKG/files/screenstructure"
DEVICE_ROOT="/storage/emulated/0/Android/data"

SS_DIR="$HOME/Desktop/ss"
TREE_DIR="$HOME/Desktop/screenstructure"

mkdir -p "$SS_DIR" "$TREE_DIR"

echo ""
echo "  RevRag Desktop Sync  (polling every 1s)"
echo "  Device       : $DEVICE"
echo "  Screenshots  -> $SS_DIR"
echo "  JSON trees   -> $TREE_DIR"
echo "  Press Ctrl-C to stop"
echo ""

pull_file() {
    local src="$1"   # full device path
    local dst="$2"   # local destination file path
    local name
    name=$(basename "$src")

    # Only pull if device file is newer than local copy
    DEVICE_MTIME=$(adb -s "$DEVICE" shell stat -c '%Y' "$src" 2>/dev/null | tr -d '\r')
    if [ -z "$DEVICE_MTIME" ]; then return; fi

    LOCAL_MTIME=0
    if [ -f "$dst" ]; then
        LOCAL_MTIME=$(stat -f '%m' "$dst" 2>/dev/null || stat -c '%Y' "$dst" 2>/dev/null)
    fi

    if [ "$DEVICE_MTIME" -gt "$LOCAL_MTIME" ]; then
        adb -s "$DEVICE" pull "$src" "$dst" > /dev/null 2>&1
        echo "  [$(date '+%H:%M:%S')]  saved  $dst"
        # Tell Finder to refresh immediately
        touch "$dst"
    fi
}

while true; do
    # Pull screenshots
    SS_FILES=$(adb -s "$DEVICE" shell ls "$DEVICE_ROOT/$DEVICE_SS/" 2>/dev/null | tr -d '\r')
    for f in $SS_FILES; do
        pull_file "$DEVICE_ROOT/$DEVICE_SS/$f" "$SS_DIR/$f"
    done

    # Pull JSON trees
    TREE_FILES=$(adb -s "$DEVICE" shell ls "$DEVICE_ROOT/$DEVICE_TREE/" 2>/dev/null | tr -d '\r')
    for f in $TREE_FILES; do
        pull_file "$DEVICE_ROOT/$DEVICE_TREE/$f" "$TREE_DIR/$f"
    done

    sleep 1
done
