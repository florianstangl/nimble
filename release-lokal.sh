#!/bin/bash
# Release vom eigenen Mac – Notweg, wenn GitHub Actions keinen Mac-Rechner bekommt.
# Macht dasselbe wie .github/workflows/build.yml: bauen, mit „Nimble Signatur“ signieren, DMG erzeugen,
# prüfen und als Release v<Version> mit Nimble_v<Version>.dmg + Nimble.dmg veröffentlichen.
#
#   bash release-lokal.sh                      Zertifikat „Nimble Signatur“ aus dem Schlüsselbund (Normalfall)
#   bash release-lokal.sh ~/…/Nimble-Signatur.p12   Zertifikat aus der Datei (Passwort wird abgefragt)
#
# Bequem über die App „Release“ (Vibe-Coding/Release-Werkzeug), die auch das Zertifikat einmalig in den
# Schlüsselbund aufnimmt. Das Passwort wird nie angezeigt oder gespeichert. Vor dem Hochladen wird gefragt.
# Probelauf ohne Zertifikat und ohne Hochladen (nur zum Testen des Skripts): NIMBLE_PROBE=1 bash release-lokal.sh
set -euo pipefail
cd "$(dirname "$0")"

REPO="florianstangl/nimble"
CERT_HASH="1928a7bc77ccd2b098f69178b3f0de7eb4a3dd89"   # wie Updater.requiredSignature
PROBE="${NIMBLE_PROBE:-0}"
P12="${1:-}"

fail() { echo "❌ $*" >&2; exit 1; }

# ── Vorab prüfen ─────────────────────────────────────────────
V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
echo "Nimble $V"
python3 - "$V" <<'PY' || fail "Changelog.json: Eintrag für Version $V fehlt oder ist fehlerhaft"
import json, sys
v = sys.argv[1]
e = next(e for e in json.load(open("Changelog.json")) if e["version"] == v)
assert e["items"] and all(i["type"] in ("neu", "besser", "behoben") and i["text"] for i in e["items"])
PY

git fetch -q origin main || [ "$PROBE" = 1 ] || fail "GitHub nicht erreichbar."
TARGET=$(git rev-parse origin/main)
# Gebaut wird genau der veröffentlichte Stand: Quellcode muss mit main übereinstimmen.
# Im Probelauf wird nichts veröffentlicht – dort genügt ein Hinweis, gebaut wird der Stand hier.
if ! git diff --quiet "$TARGET" -- Sources Package.swift Info.plist Changelog.json Installer Icon; then
  [ "$PROBE" = 1 ] || fail "Der Quellcode hier weicht von main ab. Erst nach main pushen (oder auf main wechseln)."
  echo "ℹ️  Probelauf: Stand hier ist noch nicht auf main – gebaut wird der Stand hier."
elif [ "$(git -C . show "$TARGET:Info.plist" | plutil -extract CFBundleShortVersionString raw -)" != "$V" ]; then
  fail "Auf main steht eine andere Version als $V."
fi

GH=$(command -v gh || echo "$HOME/.local/bin/gh")
[ -x "$GH" ] || fail "GitHub-Programm „gh“ fehlt (brew install gh, dann gh auth login)."
if [ "$PROBE" != 1 ]; then
  "$GH" auth status >/dev/null 2>&1 || fail "Bei GitHub nicht angemeldet: gh auth login"
  if "$GH" release view "v$V" -R "$REPO" >/dev/null 2>&1; then
    fail "Release v$V gibt es schon – nichts zu tun."
  fi
  if [ -n "$P12" ]; then
    [ -f "$P12" ] || fail "Zertifikatsdatei nicht gefunden: $P12"
  else
    # Ohne Datei: Zertifikat aus dem Schlüsselbund – schon vor dem Bauen prüfen
    IDENT=$(security find-identity -p codesigning | awk '/"Nimble Signatur"/ {print $2; exit}')
    [ -n "$IDENT" ] || fail "Zertifikat „Nimble Signatur“ ist nicht im Schlüsselbund. In der App „Release“ → „Zertifikat einrichten“ (einmalig) oder die .p12 angeben: bash release-lokal.sh ~/…/Nimble-Signatur.p12"
  fi
fi

# ── Bauen ────────────────────────────────────────────────────
echo "🔨 Baue (Release, Apple Silicon) …"
swift build -c release --arch arm64 2>&1 | tail -3
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
APP="build/Nimble.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nimble" "$APP/Contents/MacOS/Nimble"
cp Info.plist "$APP/Contents/Info.plist"
cp Changelog.json "$APP/Contents/Resources/Changelog.json"
iconutil -c icns Icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# ── Signieren (eigener, vorübergehender Schlüsselbund – der normale bleibt unberührt) ──
if [ "$PROBE" = 1 ]; then
  echo "⚠️  Probelauf: nur ad hoc signiert"
  codesign --force --deep --sign - "$APP"
elif [ -z "$P12" ]; then
  echo "✍️  Signiere mit Nimble Signatur (Schlüsselbund – macOS fragt evtl. einmal: „Immer erlauben“)"
  codesign --force --deep --sign "$IDENT" "$APP"
  codesign -v -R="identifier \"de.florian.nimble\" and certificate root = H\"$CERT_HASH\"" "$APP" \
    || fail "Signatur passt nicht zu Nimble – Updates würden abgelehnt."
else
  read -r -s -p "🔑 Passwort für das Zertifikat: " CERT_PW; echo
  KC="$PWD/build/nimble-release.keychain-db"
  KPW=$(openssl rand -hex 12)
  OLD_KCS=$(security list-keychains -d user | tr -d '"')
  cleanup() { security list-keychains -d user -s $OLD_KCS 2>/dev/null || true; security delete-keychain "$KC" 2>/dev/null || true; }
  trap cleanup EXIT
  security delete-keychain "$KC" 2>/dev/null || true
  security create-keychain -p "$KPW" "$KC"
  security set-keychain-settings -lut 3600 "$KC"
  security unlock-keychain -p "$KPW" "$KC"
  security import "$P12" -k "$KC" -P "$CERT_PW" -T /usr/bin/codesign >/dev/null || fail "Zertifikat ließ sich nicht laden (Passwort?)"
  unset CERT_PW
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KPW" "$KC" >/dev/null
  security list-keychains -d user -s "$KC" $OLD_KCS
  IDENT=$(security find-identity -p codesigning "$KC" | awk '/Nimble Signatur/ {print $2; exit}')
  [ -n "$IDENT" ] || fail "In der .p12 steckt kein Zertifikat „Nimble Signatur“."
  echo "✍️  Signiere mit Nimble Signatur"
  codesign --force --deep --keychain "$KC" --sign "$IDENT" "$APP"
  codesign -v -R="identifier \"de.florian.nimble\" and certificate root = H\"$CERT_HASH\"" "$APP" \
    || fail "Signatur passt nicht zu Nimble – Updates würden abgelehnt."
fi
codesign --verify --verbose "$APP"

# ── DMG ──────────────────────────────────────────────────────
echo "📦 Erzeuge DMG …"
mkdir -p Fertig build
OUT="$PWD/Fertig/Nimble_v$V.dmg"
tiffutil -cathidpicheck Installer/dmg-hintergrund.png Installer/dmg-hintergrund@2x.png -out build/hintergrund.tiff
# dmgbuild in eigener Umgebung unter build/ (nichts wird systemweit installiert)
[ -x build/venv/bin/python3 ] || python3 -m venv build/venv
build/venv/bin/python3 -c "import dmgbuild" 2>/dev/null || build/venv/bin/pip install --quiet dmgbuild
EXTRA="$PWD/build/extra"
rm -rf "$EXTRA" && mkdir -p "$EXTRA"
cp Installer/Hilfe.txt "$EXTRA/"
swift Installer/icons.swift "$EXTRA/Hilfe.txt" questionmark 0.34 8E8E93
for try in 1 2 3; do
  rm -f "$OUT"
  if build/venv/bin/python3 -m dmgbuild -s Installer/dmg-settings.py \
      -D app="$PWD/$APP" -D bg="$PWD/build/hintergrund.tiff" -D extra="$EXTRA" \
      --detach-retries 10 "Nimble $V" "$OUT" >/dev/null; then break; fi
  echo "dmgbuild Versuch $try fehlgeschlagen – neuer Versuch"
  sleep 5
done
[ -f "$OUT" ] || fail "DMG wurde nicht erzeugt."

# ── DMG prüfen: unbeschädigt, richtige App, richtige Signatur ──
echo "🔍 Prüfe DMG …"
hdiutil verify "$OUT" >/dev/null 2>&1 || fail "DMG ist beschädigt."
MNT=$(mktemp -d)
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$OUT" >/dev/null
DMG_V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$MNT/Nimble.app/Contents/Info.plist")
if [ "$PROBE" = 1 ]; then SIG_OK=1; else
  codesign -v -R="identifier \"de.florian.nimble\" and certificate root = H\"$CERT_HASH\"" "$MNT/Nimble.app" && SIG_OK=1 || SIG_OK=0
fi
hdiutil detach "$MNT" -quiet; rmdir "$MNT" 2>/dev/null || true
[ "$DMG_V" = "$V" ] || fail "In der DMG steckt Version $DMG_V statt $V."
[ "$SIG_OK" = 1 ] || fail "App in der DMG trägt nicht die Nimble-Signatur."
echo "✅ DMG in Ordnung: Nimble $V, $(du -h "$OUT" | cut -f1)"

if [ "$PROBE" = 1 ]; then
  echo "Probelauf fertig – nichts hochgeladen. DMG: $OUT"
  exit 0
fi

# ── Veröffentlichen (wie der Workflow) ───────────────────────
python3 - "$V" > build/changes.md <<'PY'
import json, sys
v = sys.argv[1]
e = next(x for x in json.load(open("Changelog.json")) if x["version"] == v)
labels = {"neu": "Neu", "besser": "Verbessert", "behoben": "Behoben"}
print("**Was ist neu**")
if e.get("summary"):
    print(e["summary"])
print()
for i in e["items"]:
    print(f"- {labels[i['type']]}: {i['text']}")
PY
cat > build/notes.md <<EOF
## Nimble $V – Dock your stuff

$(cat build/changes.md)

**Installieren**
1. \`Nimble_v$V.dmg\` herunterladen und öffnen.
2. Nimble auf „Programme“ ziehen.

**Beim ersten Start einmalig freischalten** – Nimble ist nicht bei Apple registriert:
Nimble öffnen → „Fertig“ → Systemeinstellungen → Datenschutz & Sicherheit → ganz unten „Dennoch öffnen“ → bestätigen.

Notfallweg im Terminal:
\`\`\`
pkill -9 -x Nimble; xattr -cr /Applications/Nimble.app; open -a Nimble
\`\`\`

**Updates** kommen automatisch: Nimble sucht einmal am Tag hier nach einer neuen Version (abschaltbar), oder Menüleisten-Symbol → „Nach Updates suchen …“. Installiert wird nur, was die Nimble-Signatur trägt.

Kostenlos und quelloffen (MIT-Lizenz). Alles bleibt auf deinem Mac – ohne Account, ohne Tracking.
EOF
cp "$OUT" Fertig/Nimble.dmg

read -r -p "🚀 Release v$V jetzt auf GitHub veröffentlichen? (j/n) " OK
[ "$OK" = "j" ] || { echo "Abgebrochen – nichts hochgeladen. DMG liegt unter $OUT"; exit 0; }
# Echtheit prüfbar machen: Prüfsumme und (mit eigenem API-Schlüssel) Virenscan bei VirusTotal
SHA=$(shasum -a 256 "$OUT" | cut -d' ' -f1)
VT=$(bash "$(dirname "$0")/virustotal.sh" "$OUT")
{
  echo
  echo "**Echtheit prüfen**"
  echo "- SHA-256 von \`Nimble_v$V.dmg\`: \`$SHA\` – vergleichen mit \`shasum -a 256 Nimble_v$V.dmg\`"
  if [ -n "$VT" ]; then echo "- Virenscan: [Bericht bei VirusTotal]($VT)"
  else echo "- Virenscan: Prüfsumme bei [VirusTotal](https://www.virustotal.com) suchen oder die DMG dort selbst prüfen lassen"; fi
  echo "- Was Nimble tut und nicht tut: [SECURITY.md](https://github.com/$REPO/blob/main/SECURITY.md)"
} >> build/notes.md
[ -n "$VT" ] && echo "🛡  VirusTotal: $VT" || echo "ℹ️  Kein VirusTotal-Schlüssel – nur die Prüfsumme steht in den Notizen."
"$GH" release create "v$V" "$OUT" Fertig/Nimble.dmg -R "$REPO" --title "Nimble $V" --target "$TARGET" \
  --notes-file build/notes.md
# Hochgeladene Dateien gegenprüfen (gleiche Größe wie geprüfte DMG) und Kopie im Nimble-Ordner ablegen
SIZE=$(stat -f%z "$OUT")
for name in "Nimble_v$V.dmg" Nimble.dmg; do
  UP=$("$GH" release view "v$V" -R "$REPO" --json assets -q ".assets[] | select(.name==\"$name\") | .size")
  [ "$UP" = "$SIZE" ] || fail "$name auf GitHub hat $UP Byte statt $SIZE – bitte das Release prüfen."
done
cp "$OUT" "../Nimble_v$V.dmg"
echo "✅ Veröffentlicht: https://github.com/$REPO/releases/tag/v$V"
echo "   Kopie: $(cd .. && pwd)/Nimble_v$V.dmg"
