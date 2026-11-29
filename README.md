# Nimble – Immer alles griffbereit

Extra-Docks, Zwischenablage mit Verlauf, #Textbausteinen und App-Sprüngen sowie Systemwerte in der Menüleiste – in einer schlanken Menüleisten-App für konzentriertes Arbeiten für macOS (Apple Silicon, ab macOS 14). Jedes Modul lässt sich einzeln ein- und ausschalten. Nur für den privaten Gebrauch.

## Installieren
1. Unter **Releases** die neueste `Nimble_vX.Y.dmg` laden und öffnen.
2. Nimble auf **Programme** ziehen.
3. **Beim ersten Start einmalig freischalten** (Nimble ist nicht bei Apple registriert): Nimble öffnen → Meldung „nicht geöffnet“ → **Fertig** → Systemeinstellungen → **Datenschutz & Sicherheit** → ganz unten **Dennoch öffnen** → bestätigen. Nimble entfernt danach den Download-Vermerk an sich selbst und startet ab dann normal.
4. Notfallweg, falls das nicht klappt – im Terminal:
   `pkill -9 -x Nimble; xattr -cr /Applications/Nimble.app; open -a Nimble`

Updates: Menüleisten-Symbol → **Update installieren …** → neue DMG auswählen. Nimble installiert nur Versionen mit der eigenen Signatur.

Beim ersten Start führt Nimble durch die Einrichtung (Module, wichtigste Einstellungen, Berechtigungen) – jeder Schritt lässt sich überspringen. Wer vorher **Dost** benutzt hat: Docks, Zwischenablage, Pins und Einstellungen werden automatisch übernommen.

Umzug oder Neuinstallation: Einstellungen → **Allgemein** → **Einstellungen sichern …**, auf dem neuen Mac **Einstellungen laden …**. Nur die Pins sichern oder teilen: Einstellungen → **Zwischenablage** → **Pins exportieren / importieren …**.

## Module
| Modul | Was es macht |
|---|---|
| **Docks** | Zusätzliche Docks in fünf Arten: Leiste, Klappleiste, Klappkreis, Leiste oder Kreis an der Maus. Eigene Kürzel (Klick daneben blendet wieder aus), Ordner, Hinweis-Punkte |
| **Zwischenablage** | Verlauf für Texte und Bilder, Suchfenster (⌃⌥V oder STRG antippen), angeheftete Einträge mit ⌘1–0 in Seiten zu je 10, #Kürzel als Textbausteine in jeder App |
| **Systemwerte** | CPU, GPU, RAM, freier Festplattenspeicher und Akku in der Menüleiste |

Systemkachel, Systemkonsole und Bewegungszähler gibt es seit Dost 0.33 als eigene App „Puls“.

### Zwischenablage – Tasten im Suchfenster
| Taste | Aktion |
|---|---|
| ↑ ↓ | Eintrag wählen |
| ↩ / Doppelklick | in die vorherige App einfügen |
| ⌘1 … ⌘0 | angehefteten Eintrag sofort einfügen |
| ⌘← ⌘→ | Seite der angehefteten Einträge wechseln |
| ⌘P | anheften / lösen |
| ⌘⌫ | löschen |
| `#` tippen | nach Kürzeln suchen |
| esc | Suche leeren / schließen |

Direktes Einfügen und #Kürzel brauchen die Berechtigung **Bedienungshilfen**. Passwörter aus Passwortmanagern werden nie gespeichert; alles bleibt lokal.

## Selbst bauen
`bash build.sh` (braucht die Command Line Tools: `xcode-select --install`). Bei jedem Push baut GitHub Actions die DMG und hängt sie an das Release der aktuellen Version.
