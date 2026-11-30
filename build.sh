#!/bin/bash
# Baut Nimble.app, erzeugt eine weitergebbare DMG im Ordner "Fertig"
# und installiert die App auf diesem Mac.
set -euo pipefail
cd "$(dirname "$0")"
xattr -dr com.apple.quarantine . 2>/dev/null || true

if ! command -v swift >/dev/null 2>&1; then
  echo "❌ Swift wurde nicht gefunden."
  echo "   Installiere die kostenlosen Entwicklerwerkzeuge mit:  xcode-select --install"
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
echo "🔨 Baue Nimble $VERSION (Apple Silicon) …"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/Nimble.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nimble" "$APP/Contents/MacOS/Nimble"
cp Info.plist "$APP/Contents/Info.plist"
cp Changelog.json "$APP/Contents/Resources/Changelog.json"
if [ -d Icon/AppIcon.iconset ]; then
  iconutil -c icns Icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Signieren: mit Zertifikat "Nimble Lokal", falls vorhanden – sonst lokal ohne Zertifikat
if security find-identity -p codesigning 2>/dev/null | grep -q "Nimble Lokal"; then
  echo "🔏 Signiere mit Zertifikat „Nimble Lokal“"
  codesign --force --deep --sign "Nimble Lokal" "$APP" >/dev/null
else
  codesign --force --deep --sign - "$APP" >/dev/null
fi

# Weitergebbare DMG bauen: App + Verknüpfung zu "Programme" + Anleitung
echo "📦 Erzeuge Fertig/Nimble_v$VERSION.dmg …"
mkdir -p Fertig
STAGE="build/dmg"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Programme"
cp Installer/Hilfe.txt "$STAGE/"
rm -f "Fertig/Nimble_v$VERSION.dmg"
hdiutil create -volname "Nimble $VERSION" -srcfolder "$STAGE" -ov -format UDZO \
  "Fertig/Nimble_v$VERSION.dmg" >/dev/null

# Auf diesem Mac installieren
pkill -x Nimble 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Nimble.app
cp -R "$APP" /Applications/Nimble.app
touch /Applications/Nimble.app

echo ""
echo "✅ Fertig!"
echo "   • Installiert:  /Applications/Nimble.app"
echo "   • Zum Weitergeben:  $(pwd)/Fertig/Nimble_v$VERSION.dmg"
open /Applications/Nimble.app
open Fertig
