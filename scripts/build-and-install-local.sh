#!/bin/bash
set -euo pipefail

# Build Lino & lino-agent via SwiftPM (no Xcode required) and install into /Applications/Lino.app
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="/Applications/Lino.app"
ENTITLEMENTS="$ROOT_DIR/lino/Info/lino-unsigned.entitlements"
BACKUP_DIR="$HOME/Library/Application Support/Lino/lino-upgrade-backup-$(date +%Y%m%d_%H%M%S)"

cd "$ROOT_DIR"

echo "==> Building lino-agent..."
mkdir -p .build/custom
swiftc -O -target x86_64-apple-macosx15.0 \
  -o .build/custom/lino-agent \
  lino-agent/main.swift \
  lino-agent/UDSClient.swift \
  lino/Features/Agent/Models/AgentCLIContract.swift

echo "==> Building Lino (Release)..."
swift build -c release

echo "==> Backing up current binaries & data to $BACKUP_DIR..."
mkdir -p "$BACKUP_DIR"
cp "$APP/Contents/MacOS/Lino" "$BACKUP_DIR/Lino.orig" 2>/dev/null || true
cp "$APP/Contents/Helpers/lino-agent" "$BACKUP_DIR/lino-agent.orig" 2>/dev/null || true
cp "$HOME/Library/Application Support/Lino"/LinoData.sqlite* "$BACKUP_DIR/" 2>/dev/null || true
cp "$HOME/Library/Application Support/Lino"/passwords-vault.enc "$BACKUP_DIR/" 2>/dev/null || true
cp "$HOME/Library/Application Support/Lino"/.passwords-vault.key "$BACKUP_DIR/" 2>/dev/null || true
cp "$HOME/Library/Preferences/com.linobrowser.app.plist" "$BACKUP_DIR/" 2>/dev/null || true

echo "==> Quitting running Lino..."
pkill -TERM -x Lino 2>/dev/null || true
for _ in $(seq 1 30); do
  pgrep -x Lino >/dev/null 2>&1 || break
  sleep 0.2
done
pkill -KILL -x Lino 2>/dev/null || true
sleep 0.5

echo "==> Installing new Lino and lino-agent into $APP..."
rm -f "$APP/Contents/MacOS/Lino" "$APP/Contents/Helpers/lino-agent"
cp "$ROOT_DIR/.build/release/Lino" "$APP/Contents/MacOS/Lino"
cp "$ROOT_DIR/.build/custom/lino-agent" "$APP/Contents/Helpers/lino-agent"
chmod +x "$APP/Contents/MacOS/Lino" "$APP/Contents/Helpers/lino-agent"
strip -x "$APP/Contents/MacOS/Lino" 2>/dev/null || true

echo "==> Applying ad-hoc code signatures..."
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/lino-agent"
codesign --force --sign - --timestamp=none "$APP/Contents/Resources/bin/sing-box"
if [ -f "$APP/Contents/Frameworks/libLinoSpacesUI.dylib" ]; then
  codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/libLinoSpacesUI.dylib"
fi
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Relaunching Lino in background..."
open -g -a "$APP"

echo "==> Waiting for agent.sock..."
for _ in $(seq 1 40); do
  if lino-agent spaces >/dev/null 2>&1; then
    echo "Done! Lino is up and responding."
    exit 0
  fi
  sleep 0.5
done

echo "Warning: Lino launched, but agent.sock did not respond within 20s."
exit 1
