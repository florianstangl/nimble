# Dost – Dock your Stuff

Extra-Docks, Zwischenablage mit Verlauf und #Textbausteinen, Systemwerte in der Menüleiste und ein Bewegungszähler – in einer schlanken Menüleisten-App für macOS (Apple Silicon, ab macOS 14). Jedes Modul lässt sich einzeln ein- und ausschalten. Nur für den privaten Gebrauch.

## Installieren
1. Unter **Releases** die neueste `Dost_vX.Y.dmg` laden und öffnen.
2. Dost auf **Programme** ziehen.
3. **Beim ersten Start einmalig freischalten** (Dost ist nicht bei Apple registriert): Dost öffnen → Meldung „nicht geöffnet“ → **Fertig** → Systemeinstellungen → **Datenschutz & Sicherheit** → ganz unten **Dennoch öffnen** → bestätigen. Dost entfernt danach den Download-Vermerk an sich selbst und startet ab dann normal.
4. Notfallweg, falls das nicht klappt – im Terminal:
   `pkill -9 -x Dost; xattr -cr /Applications/Dost.app; open -a Dost`

Updates: Menüleisten-Symbol → **Update installieren …** → neue DMG auswählen. Dost installiert nur Versionen mit der eigenen Signatur.

Umzug oder Neuinstallation: Einstellungen → **Allgemein** → **Einstellungen sichern …**, auf dem neuen Mac **Einstellungen laden …**. Im Willkommensfenster kann man das macOS-Dock in thematische Docks aufteilen lassen – nur auf Knopfdruck, „Zurücksetzen“ macht es rückgängig.

## Module
| Modul | Was es macht |
|---|---|
| **Docks** | Zusätzliche Docks in fünf Arten: Leiste, Klappleiste, Klappkreis, Leiste oder Kreis an der Maus. Eigene Kürzel (Klick daneben blendet wieder aus), Ordner, Hinweis-Punkte |
| **Zwischenablage** | Verlauf für Texte und Bilder, Suchfenster (⌃⌥V oder STRG antippen), angeheftete Einträge mit ⌘1–0 in Seiten zu je 10, #Kürzel als Textbausteine in jeder App |
| **Systemwerte** | CPU, GPU, RAM, Festplatte und Akku in der Menüleiste, Systemkachel, Systemkonsole (Protokoll, Prozesse, Netzwerk) |
| **Bewegung** | Zählt Klicks, Scrollen, Mausweg und Tastenanschläge mit Statistik |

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
