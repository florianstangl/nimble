#!/bin/bash
# Baut Dost.app, erzeugt eine weitergebbare DMG im Ordner "Fertig"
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
echo "🔨 Baue Dost $VERSION (Apple Silicon) …"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/Dost.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Dost" "$APP/Contents/MacOS/Dost"
cp Info.plist "$APP/Contents/Info.plist"
if [ -d Icon/AppIcon.iconset ]; then
  iconutil -c icns Icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Signieren: mit Zertifikat "Dost Lokal", falls vorhanden – sonst lokal ohne Zertifikat
if security find-identity -p codesigning 2>/dev/null | grep -q "Dost Lokal"; then
  echo "🔏 Signiere mit Zertifikat „Dost Lokal“"
  codesign --force --deep --sign "Dost Lokal" "$APP" >/dev/null
else
  codesign --force --deep --sign - "$APP" >/dev/null
fi

# Weitergebbare DMG bauen: App + Verknüpfung zu "Programme" + Anleitung
echo "📦 Erzeuge Fertig/Dost_v$VERSION.dmg …"
mkdir -p Fertig
STAGE="build/dmg"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Programme"
cp "Bitte zuerst lesen.txt" "$STAGE/"
rm -f "Fertig/Dost_v$VERSION.dmg"
hdiutil create -volname "Dost $VERSION" -srcfolder "$STAGE" -ov -format UDZO \
  "Fertig/Dost_v$VERSION.dmg" >/dev/null

# Auf diesem Mac installieren
pkill -x Dost 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Dost.app
cp -R "$APP" /Applications/Dost.app
touch /Applications/Dost.app

echo ""
echo "✅ Fertig!"
echo "   • Installiert:  /Applications/Dost.app"
echo "   • Zum Weitergeben:  $(pwd)/Fertig/Dost_v$VERSION.dmg"
open /Applications/Dost.app
open Fertig
