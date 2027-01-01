#!/bin/bash
set -euo pipefail

# Build Lino & lino-agent via SwiftPM (no Xcode required), sync updated WebScripts/AdBlock/L10n
# resources, and install into /Applications/Lino.app
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="/Applications/Lino.app"
APP_RESOURCES="$APP/Contents/Resources"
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

echo "==> Backing up current binaries, metadata & data to $BACKUP_DIR..."
mkdir -p "$BACKUP_DIR"
cp "$APP/Contents/MacOS/Lino" "$BACKUP_DIR/Lino.orig" 2>/dev/null || true
cp "$APP/Contents/Helpers/lino-agent" "$BACKUP_DIR/lino-agent.orig" 2>/dev/null || true
cp "$APP/Contents/Info.plist" "$BACKUP_DIR/Info.plist.orig" 2>/dev/null || true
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

echo "==> Syncing updated WebScripts, AdBlock, and localization resources..."
cp -f "$ROOT_DIR/lino/Resources/WebScripts/"*.js "$APP_RESOURCES/"
cp -f "$ROOT_DIR/lino/Resources/AdBlock/"* "$APP_RESOURCES/"
if [ -d "$ROOT_DIR/.build/release/swift-psl_PublicSuffixList.bundle" ]; then
  rm -rf "$APP_RESOURCES/swift-psl_PublicSuffixList.bundle"
  ditto "$ROOT_DIR/.build/release/swift-psl_PublicSuffixList.bundle" "$APP_RESOURCES/swift-psl_PublicSuffixList.bundle"
fi
if [ -d "$ROOT_DIR/.build/release/Sparkle.framework" ]; then
  rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
  ditto "$ROOT_DIR/.build/release/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
  rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Headers" \
         "$APP/Contents/Frameworks/Sparkle.framework/PrivateHeaders" \
         "$APP/Contents/Frameworks/Sparkle.framework/Modules" \
         "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Headers" \
         "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/PrivateHeaders" \
         "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Modules"
fi

# Compile Localizable.xcstrings into en.lproj / zh-Hans.lproj binary .strings plists
python3 - "$ROOT_DIR/lino/Resources/Localizable.xcstrings" "$APP_RESOURCES" <<'PYEOF'
import json
import os
import plistlib
import sys

xcstrings_path, res_dir = sys.argv[1], sys.argv[2]
with open(xcstrings_path, "r", encoding="utf-8") as f:
    catalog = json.load(f)

source_lang = catalog.get("sourceLanguage", "en")
strings_by_lang = {"en": {}, "zh-Hans": {}}

for key, entry in catalog.get("strings", {}).items():
    locs = entry.get("localizations", {})
    for lang in strings_by_lang:
        val = locs.get(lang, {}).get("stringUnit", {}).get("value")
        if val is None and lang == source_lang:
            val = key
        if val is not None:
            strings_by_lang[lang][key] = val

for lang, table in strings_by_lang.items():
    out_dir = os.path.join(res_dir, f"{lang}.lproj")
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, "Localizable.strings")
    with open(out_path, "wb") as f:
        plistlib.dump(table, f, fmt=plistlib.FMT_BINARY)
    print(f"    Compiled {len(table)} strings -> {out_path}")
PYEOF
plutil -lint "$APP_RESOURCES/en.lproj/Localizable.strings" "$APP_RESOURCES/zh-Hans.lproj/Localizable.strings"

# Sync Info.plist version from project.yml
MARKETING_VER=$(awk '/MARKETING_VERSION:/ {print $2; exit}' "$ROOT_DIR/project.yml")
BUILD_VER=$(awk '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' "$ROOT_DIR/project.yml")
if [ -n "$MARKETING_VER" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING_VER" "$APP/Contents/Info.plist"
fi
if [ -n "$BUILD_VER" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_VER" "$APP/Contents/Info.plist"
fi
# Retire legacy DYLD_INSERT_LIBRARIES sidebar dylib now that SidebarWorkspaceListView & Space Groups are native
/usr/libexec/PlistBuddy -c "Delete :LSEnvironment:DYLD_INSERT_LIBRARIES" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :LSEnvironment" "$APP/Contents/Info.plist" 2>/dev/null || true

echo "==> Applying ad-hoc code signatures..."
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/lino-agent"
codesign --force --sign - --timestamp=none "$APP/Contents/Resources/bin/sing-box"
if [ -d "$APP/Contents/Frameworks/Sparkle.framework/Versions/B" ]; then
  SPARKLE_B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for xpc in "$SPARKLE_B"/XPCServices/*.xpc; do
    [ -d "$xpc" ] && codesign --force --sign - --timestamp=none "$xpc"
  done
  [ -d "$SPARKLE_B/Updater.app" ] && codesign --force --sign - --timestamp=none "$SPARKLE_B/Updater.app"
  [ -f "$SPARKLE_B/Autoupdate" ] && codesign --force --sign - --timestamp=none "$SPARKLE_B/Autoupdate"
  codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/Sparkle.framework"
fi
if [ -f "$APP/Contents/Frameworks/libLinoSpacesUI.dylib" ]; then
  codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/libLinoSpacesUI.dylib"
fi
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Relaunching Lino in background..."
open -g -a "$APP"

echo "==> Waiting for agent.sock..."
for _ in $(seq 1 40); do
  if lino-agent spaces >/dev/null 2>&1; then
    echo "Done! Lino ($MARKETING_VER build $BUILD_VER) is up and responding."
    exit 0
  fi
  sleep 0.5
done

echo "Warning: Lino launched, but agent.sock did not respond within 20s."
exit 1
