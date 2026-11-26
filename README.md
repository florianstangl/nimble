# Dost – Dock your Stuff

Extra-Docks, Zwischenablage mit Verlauf und #Textbausteinen, Systemwerte in der Menüleiste und ein Bewegungszähler – in einer schlanken Menüleisten-App für macOS (Apple Silicon, ab macOS 14). Jedes Modul lässt sich einzeln ein- und ausschalten. Nur für den privaten Gebrauch.

## Installieren
1. Unter **Releases** die neueste `Dost_vX.Y.dmg` laden und öffnen.
2. Dost auf **Programme** ziehen. Das DMG-Fenster zeigt die nächsten Schritte.
3. **Beim ersten Start (einmalig):** Dost doppelklicken → Meldung „wurde nicht geöffnet“ → **Fertig** → Systemeinstellungen → **Datenschutz & Sicherheit** → ganz nach unten → **Dennoch öffnen** → bestätigen.
4. Startet trotzdem nichts? Im Terminal: `xattr -cr /Applications/Dost.app && open -a Dost`

Dost ist nicht bei Apple notarisiert, deshalb dieser einmalige Schritt. Updates: Menüleisten-Symbol → **Update installieren …** → neue DMG auswählen.

## Module
| Modul | Was es macht |
|---|---|
| **Docks** | Zusätzliche Docks: fest am Rand, als Stapel, Kreis oder Pop-up an der Maus; eigene Kürzel, Ordner, Hinweis-Punkte |
| **Zwischenablage** | Verlauf für Texte und Bilder, Suchfenster (⌃⌥V oder STRG antippen), angeheftete Einträge mit ⌘1–0 in Seiten zu je 10, #Kürzel als Textbausteine in jeder App |
| **Systemwerte** | CPU, GPU, RAM, Festplatte und Akku in der Menüleiste, Systemkachel, Systemkonsole mit Terminal |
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
