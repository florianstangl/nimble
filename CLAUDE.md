# Dost – Hinweise für Claude Code

Menüleisten-App für macOS (Apple Silicon, ab macOS 14): Zusatz-Docks, Zwischenablage mit #Kürzeln,
Systemwerte, Bewegungszähler. Alles auf Deutsch (Oberfläche, Kommentare, Commit-Texte).

## Bauen
- Lokal: `bash build.sh` → baut, signiert, installiert nach /Applications, legt `Fertig/Dost_v<Version>.dmg` an.
  Braucht nur die Command Line Tools (`xcode-select --install`), kein Xcode.
- GitHub Actions (`.github/workflows/build.yml`) baut bei jedem Push auf `main` auf macOS 27,
  signiert mit dem Zertifikat „Dost Signatur“ (Secrets `DOST_CERT_P12`, `DOST_CERT_PASSWORD`)
  und hängt `Dost_v<Version>.dmg` an das Release `v<Version>`.
- Version steht in `Info.plist` (`CFBundleShortVersionString` + `CFBundleVersion`). Bei jeder
  ausgelieferten Änderung beide erhöhen. Dateinamen immer mit Versionsnummer.

## Wichtige Regeln für den Code
- SwiftPM, Swift-5-Sprachmodus. **Keine SwiftUI-Makros** wie `@State`, `@FocusState`, `@Observable`:
  Mit den Command Line Tools fehlt das Makro-Plugin. Stattdessen `ObservableObject`, `@StateObject`,
  `@ObservedObject`, `@Published`, `@AppStorage`, `Binding(get:set:)`.
- UI-Klassen sind `@MainActor`. In Timer- und NSEvent-Closures `MainActor.assumeIsolated { … }`,
  aus C-Callbacks und Hintergrund-Queues `Task { @MainActor in … }`.
- `NSAnimationContext.runAnimationGroup` innerhalb von `Task`s immer mit `completionHandler: nil`
  aufrufen (sonst greift die async-Überladung).
- Einstellungen: `AppConfig` in `Models.swift`. Neue Felder immer mit `decodeIfPresent` und Standardwert
  dekodieren, damit alte `docks.json` weiter laden. Daten liegen in `~/Library/Application Support/Dost`.

## Aufbau (Sources/Dost)
- `AppDelegate.swift` – Menüleisten-Menü, Fenster, Module ein/aus
- `DockController.swift` – Docks anlegen, Position, Auf-/Zuklappen, Tastenkürzel
- `DockViews.swift` – DockPanel, Container, IconView (Symbol), Trenner
- `DockFan.swift` – FanView: Stapel, Reihe, Kreis, Magnet-Effekt (Rahmen werden selbst gesetzt)
- `ClipboardController/-Store/-Panel/-SettingsView.swift` – Modul Zwischenablage (3 Spalten, #Kürzel)
- `MenuBarStats`, `StatsTile`, `ConsoleWindow`, `SystemStats` – Modul Systemwerte (Konsole nur Anzeige, bewusst kein Terminal)
- `InputTracker`, `TrackerView`, `MotionTile` – Modul Bewegung
- `ModulesView.swift` – Willkommensfenster und Reiter „Module“
- `Updater.swift` – „Update installieren …“ (ersetzt die App aus einer DMG). Installiert nur Apps mit dem
  Zertifikat „Dost Signatur“ (Hash in `requiredSignature`). Wird das Zertifikat ersetzt, Hash dort mitändern.
- `Installer/` – DMG-Fenster (Hintergrundbild per `hintergrund.py`, `Hilfe.txt`, dmgbuild-Einstellungen)

## Roadmap
`ROADMAP.md` – offene Verbesserungen in Arbeitsreihenfolge. Erledigtes abhaken und die Version dazuschreiben.

## Vorlieben des Besitzers
- Ruhige, weiche Animationen; kein Gezappel, kein „Schnickschnack“. Stapel nur als Reihe oder Kreis.
- Erst bauen und ausliefern, wenn es kompiliert; Fehler im CI-Log prüfen (`gh run view --log`).
