<p align="center">
  <img src="Icon/AppIcon.png" width="128" alt="Nimble">
</p>

<h1 align="center">Nimble</h1>
<p align="center"><b>Immer alles griffbereit.</b><br>
Docks, Zwischenablage und Datei-Ablage für die Menüleiste deines Macs – kostenlos, quelloffen, ohne Account.</p>

<p align="center">
  <a href="https://github.com/florianstangl/nimble/releases/latest"><b>⬇︎ Neueste Version laden</b></a>
  · macOS 14 oder neuer · Apple Silicon
</p>

---

## Was Nimble macht

Nimble wohnt als kleines Zeichen mit drei Punkten in der Menüleiste. Jedes Modul lässt sich einzeln ein- und ausschalten – was aus ist, läuft gar nicht.

| Modul | Was es macht |
|---|---|
| **Docks** | Zusätzliche Docks für Apps, Ordner, Dateien und Links – als Leiste, Klappleiste, Klappkreis oder direkt an der Maus. Eigene Tastenkürzel, Ordner-Menüs, Hinweis-Punkte wie im macOS-Dock. |
| **Zwischenablage** | Verlauf für Texte und Bilder mit Suche (⌃⌥V oder ⌃ kurz antippen). Pinnwand mit Seiten, Einfügen per ⌘1–0, #Kürzel als Textbausteine in jeder App, Texterkennung und einfache Bildbearbeitung. |
| **Ablage** | Dateien kurz parken: beim Ziehen die Maus schütteln, Dateien ablegen, später woanders hinziehen. Liegt etwas drin, leuchtet der große Punkt in der Menüleiste orange. Dazu ⌘X / ⌘V zum Verschieben im Finder. |
| **Systemwerte** | CPU, GPU, Arbeitsspeicher, freier Speicher und Akku in der Menüleiste. |

Beim ersten Start führt Nimble durch eine kurze Einrichtung: Module wählen, wichtigste Einstellungen, Berechtigungen. Jeder Schritt lässt sich überspringen.

## Installieren

1. [Neueste `Nimble_vX.Y.dmg`](https://github.com/florianstangl/nimble/releases/latest) laden und öffnen.
2. Nimble auf **Programme** ziehen.
3. **Beim ersten Start einmalig freischalten** – Nimble ist nicht bei Apple registriert (das kostet 99 € im Jahr):
   Nimble öffnen → Meldung „nicht geöffnet“ → **Fertig** → Systemeinstellungen → **Datenschutz & Sicherheit** → ganz unten **Dennoch öffnen** → bestätigen.
   Danach startet Nimble ganz normal.
4. Notfallweg, falls das nicht klappt – im Terminal:
   ```
   pkill -9 -x Nimble; xattr -cr /Applications/Nimble.app; open -a Nimble
   ```

### Updates

Nimble sucht einmal am Tag hier auf GitHub nach einer neuen Version und fragt dann, ob es sie installieren soll. Abschaltbar unter Einstellungen → **Allgemein** → **Updates**; von Hand über das Menüleisten-Symbol → **Nach Updates suchen …**.

Jede Version ist mit dem Zertifikat „Nimble Signatur“ signiert. Nimble installiert nur Updates mit genau dieser Signatur – eine veränderte oder fremde Datei wird abgelehnt.

### Umzug und Sichern

- Alles mitnehmen: Einstellungen → **Allgemein** → **Einstellungen sichern …**, auf dem neuen Mac **Einstellungen laden …**.
- Nur die Pins sichern oder mit anderen teilen: Einstellungen → **Zwischenablage** → **Pins exportieren / importieren …** (der Verlauf ist nie dabei).
- Wer vorher **Dost** benutzt hat: Docks, Zwischenablage, Pins und Einstellungen übernimmt Nimble beim ersten Start automatisch.

## Datenschutz

- Alles bleibt auf deinem Mac (`~/Library/Application Support/Nimble`). Kein Account, keine Werbung, kein Tracking, keine Analyse.
- Die einzige Verbindung ins Internet ist die Update-Suche: eine Anfrage an die öffentliche GitHub-Schnittstelle, ohne Daten über dich, deinen Mac oder deine Inhalte. Sie lässt sich abschalten.
- Passwörter aus Passwortmanagern und als vertraulich markierte Inhalte zeichnet die Zwischenablage nie auf. Einzelne Apps lassen sich zusätzlich ausschließen.

### Berechtigungen

| Berechtigung | Wofür |
|---|---|
| **Bedienungshilfen** | Direktes Einfügen, #Kürzel, ⌘X im Finder, Hinweis-Punkte in Docks, Kürzel mit Maustasten |
| **Bildschirmaufnahme** | Nur für Bildschirmfotos aus Nimble heraus |

Beides ist freiwillig – ohne die Freigabe fehlen nur die jeweiligen Funktionen.

## Zwischenablage – Tasten im Suchfenster

| Taste | Aktion |
|---|---|
| ↑ ↓ | Eintrag wählen |
| ↩ / Doppelklick | in die vorherige App einfügen |
| ⌘1 … ⌘0 | angehefteten Eintrag sofort einfügen |
| ⌘← ⌘→ | Seite der Pinnwand wechseln |
| ⌘P | anheften / lösen |
| ⌘⌫ | löschen |
| `#` tippen | nach Kürzeln suchen |
| esc | Suche leeren / schließen |

Die ausführliche Anleitung steckt in der App: Einstellungen → **Anleitung**.

## Selbst bauen

Braucht nur die Command Line Tools (`xcode-select --install`), kein Xcode:

```
swift build -c release --arch arm64
```

`bash build.sh` baut, signiert, installiert nach /Applications und legt eine DMG an.

Offizielle Versionen baut GitHub Actions bei jedem Push auf `main` und hängt die DMG an das Release `v<Version>`. Dafür braucht das Repo die Secrets `NIMBLE_CERT_P12` (Zertifikat als Base64) und `NIMBLE_CERT_PASSWORD` – ohne sie bricht der Build ab. Selbst gebaute Versionen tragen eine andere Signatur und lassen sich deshalb nicht über die Update-Funktion einer offiziellen Version installieren.

## Lizenz

[MIT](LICENSE) – frei nutzbar, auch zum Verändern und Weitergeben, solange der Copyright-Hinweis erhalten bleibt.

Von Florian Stangl · [leben-offroad.de](https://leben-offroad.de)
