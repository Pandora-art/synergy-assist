#!/bin/bash
# Сборка и установка Synergy Assist
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Synergy Assist"
BUNDLE="build/$APP_NAME.app"

echo "→ компилирую"
mkdir -p build
swiftc -O -swift-version 5 -o build/SynergyAssist \
    Sources/*.swift \
    -framework AppKit -framework SwiftUI -lsqlite3

echo "→ собираю бандл"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp build/SynergyAssist "$BUNDLE/Contents/MacOS/SynergyAssist"
cp Resources/Info.plist "$BUNDLE/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$BUNDLE/Contents/Resources/AppIcon.icns"
fi

SIGN_ID="Synergy Assist Local Signing"
if security find-identity -p codesigning | grep -q "$SIGN_ID"; then SIGN="$SIGN_ID"; else SIGN="-"; echo "! сертификат не найден, ad-hoc (доступ будет слетать)"; fi
echo "→ подписываю ($SIGN)"
codesign --force --deep --sign "$SIGN" -i ru.synergy.assist "$BUNDLE"

echo "→ устанавливаю в ~/Documents"
DEST="$HOME/Documents/$APP_NAME.app"
rm -rf "$DEST"
cp -R "$BUNDLE" "$DEST"
codesign --force --deep --sign "$SIGN" -i ru.synergy.assist "$DEST"

echo "→ перезапускаю"
pkill -f "Synergy Assist.app/Contents/MacOS/SynergyAssist" 2>/dev/null || true
sleep 0.5
open "$DEST"

echo "готово: $DEST"
