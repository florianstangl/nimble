<p align="center">
  <img src="Icon/AppIcon.png" width="128" alt="Nimble">
</p>

<h1 align="center">Nimble</h1>
<p align="center"><b>Dock your stuff.</b><br>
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
| **Zwischenablage** | Verlauf für Texte und Bilder mit Suche (⌃⌥V oder Strg doppelt tippen). Pinnwand mit Seiten, Einfügen per ⌘1–0, #Kürzel als Textbausteine in jeder App, Texterkennung und einfache Bildbearbeitung. |
| **Ablage** | Dateien kurz parken: beim Ziehen die Maus schütteln, Dateien ablegen, später woanders hinziehen. Liegt etwas drin, leuchtet der große Punkt in der Menüleiste orange. Dazu ⌘X / ⌘V zum Verschieben im Finder. |
| **Systemwerte** | CPU, GPU, Arbeitsspeicher, freier Speicher, Akku und Lüfter in der Menüleiste. |
| **Mikrofon** | Mikrofon-Symbol in der Menüleiste: zeigt, welches Mikrofon gerade aufnimmt und für welche App, und stellt die Toneingabe um. |
| **Makros** | Mehrere Schritte mit einem Tastenkürzel, z. B. einen Slack-Channel öffnen und einen Text mit dem kopierten Link einsetzen. Schickt nie selbst etwas ab (anfangs aus). |
| **Bildschirmaufnahme** | Bereich, Fenster oder Bildschirm als Video mit Mikrofon und Systemton, leuchtendem Rahmen, Pause und Schneiden (ab macOS 15, anfangs aus). |

### Warum „Nimble“?

Nimble heißt **flink, wendig, behände**. So soll sich die App anfühlen: Was du brauchst – ein Programm, ein Textbaustein, eine Datei – ist mit einem Griff da, und danach ist Nimble wieder aus dem Weg. Dazu passt „Dock your stuff“: Deine Sachen legen dort an, wo du arbeitest. Die drei aufsteigenden Punkte im Zeichen stehen für einen kleinen, leichten Sprung.

Beim ersten Start führt Nimble durch eine kurze Einrichtung: Module wählen, wichtigste Einstellungen, Berechtigungen. Jeder Schritt lässt sich überspringen.

## Installieren

1. [`Nimble.dmg`](https://github.com/florianstangl/nimble/releases/latest/download/Nimble.dmg) laden (immer die neueste Version, Änderungen unter [Releases](https://github.com/florianstangl/nimble/releases/latest)) und öffnen.
2. Nimble auf **Programme** ziehen.
3. **Beim ersten Start einmalig freischalten** – Nimble ist nicht bei Apple registriert:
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

## Datenschutz

- Alles bleibt auf deinem Mac (`~/Library/Application Support/Nimble`). Kein Account, keine Werbung, kein Tracking, keine Analyse.
- Die einzige Verbindung ins Internet ist die Update-Suche: eine Anfrage an die öffentliche GitHub-Schnittstelle, ohne Daten über dich, deinen Mac oder deine Inhalte. Sie lässt sich abschalten. (Fehlt für das Transkript ein Sprachmodell, lädt es macOS nach deiner Zustimmung einmalig von Apple – Nimble sendet dabei nichts.)
- Passwörter aus Passwortmanagern und als vertraulich markierte Inhalte zeichnet die Zwischenablage nie auf. Einzelne Apps lassen sich zusätzlich ausschließen.

### Berechtigungen

| Berechtigung | Wofür |
|---|---|
| **Bedienungshilfen** | Direktes Einfügen, #Kürzel, Doppeltipp, ⌘X im Finder, Hinweis-Punkte in Docks, Kürzel mit Maustasten |
| **Bildschirmaufnahme** | Bildschirmfotos und Videos – nur, wenn du sie startest |
| **Mikrofon** | Nur für Aufnahmen mit deiner Stimme |

Alles ist freiwillig – ohne die Freigabe fehlen nur die jeweiligen Funktionen.

## Sicherheit

Ein offizielles Zertifikat „virenfrei“ gibt es für Mac-Apps nicht. Deshalb lässt sich bei Nimble alles selbst nachprüfen:

- **Was Nimble nicht tut:** keine Daten ins Netz, kein Konto, kein Tracking, kein nachgeladener Code. Die einzige Verbindung ist die abschaltbare Update-Suche bei GitHub.
- **Echtheit:** Jede Version ist signiert. Die Release-Notizen nennen die SHA-256-Prüfsumme der DMG und verlinken den Virenscan bei VirusTotal.
- **Selbst beobachten:** Mit einer Firewall wie [LuLu](https://objective-see.org/products/lulu.html) siehst du jede Verbindung.
- **Lücke gefunden?** Bitte vertraulich melden – wie, steht in der [Sicherheits-Seite](SECURITY.md).

Alle Details, Prüfbefehle und warum Nimble nicht bei Apple registriert ist: [SECURITY.md](SECURITY.md).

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

Copyright © 2026 Florian Stangl. Veröffentlicht unter der [MIT-Lizenz](LICENSE) – frei nutzbar, auch zum Verändern und Weitergeben, solange der Copyright-Hinweis erhalten bleibt.

## Kontakt

Fragen, Ideen oder einen Fehler gefunden? Schreib mir über das [Kontaktformular](https://kontakt.leben-offroad.de/kontakt.php) oder eröffne ein [Issue](https://github.com/florianstangl/nimble/issues).

© 2026 Florian Stangl · [leben-offroad.de](https://leben-offroad.de)
