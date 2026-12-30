# Nimble – Hinweise für Claude Code

Nimble – „Dock your stuff“ (Nimble heißt flink, wendig; Zeichen: drei Punkte als kleiner Sprung;
Erklärung des Namens steht in README und Anleitung → Überblick). Menüleisten-App für macOS (Apple Silicon, ab macOS 14) für konzentriertes
Arbeiten: Zusatz-Docks, Zwischenablage mit Pins, #Kürzeln und App-Sprüngen, Ablage für Dateien, Systemwerte in der
Menüleiste. Alles auf Deutsch. Hieß bis 0.43 „Dost“ (Bundle-ID `de.florian.dost`); ab 1.0 `de.florian.nimble`.
Beim ersten Start kopiert `Migration` (Paths.swift) `~/Library/Application Support/Dost` nach `…/Nimble` und beendet
ein laufendes Dost vorher. Projektordner `Vibe-Coding/Nimble` (Quellcode in `src`). Repo: `florianstangl/nimble` (öffentlich, MIT);
Remote `origin` = nimble, Remote `dost` = altes privates `florianstangl/dost` (nur noch Archiv).
Systemkachel, Systemkonsole und Bewegungszähler sind seit 0.33 in der eigenen App „Puls“ (`../../Puls`) –
nicht wieder in Nimble einbauen.

## Abweichungen von den Vibecoding-Grundregeln
- Native macOS-App (Swift/SwiftUI) statt Single-File-HTML; Daten in `~/Library/Application Support/Nimble`
  statt localStorage. Offline, ohne Account, ohne Tracking – wie alle Vibecoding-Tools.
- Schrift: macOS-Systemschrift (SF) statt Barlow Condensed, damit Nimble wie ein Teil von macOS wirkt.
- Footer-Pflicht: Versionszeile unten im Einstellungsfenster („Nimble 1.0 · Handgemacht, frei verschenkt · © …“).
  Klick auf die Versionsnummer öffnet „Was ist neu“. Im Menüleisten-Menü steht bewusst keine Version.
- Einzige Netzverbindung: `UpdateCheck` fragt höchstens einmal am Tag die öffentliche GitHub-API nach dem neuesten
  Release (abschaltbar, `updateCheckAuto` in UserDefaults; ohne Netz passiert nichts). Keine Nutzerdaten in der Anfrage.
- Sicherheit: `SECURITY.md` (was Nimble tut/nicht tut, Prüfbefehle, vertraulich melden). Beim Release kommen
  SHA-256 und – mit eigenem API-Schlüssel – ein VirusTotal-Link in die Notizen (`virustotal.sh`). Kommt ein neuer
  Netzzugriff dazu, SECURITY.md und README anpassen.
- Kein Apple-Entwicklerkonto (bewusst, zu teuer für ein kostenloses Werkzeug). Freischaltung per
  „Dennoch öffnen“; danach entfernt der `SelfInstaller` den Quarantäne-Vermerk selbst.

## Farbpalette
- Zeichen: drei aufsteigende Punkte, App-Symbol Graphit `#383838`→`#1A1A1A` mit Punkten `#F5F5F5`
  (`Icon/make_icon.swift` erzeugt Iconset und PNG; `NimbleMark` in `Mark.swift` zeichnet das Menüleisten-Zeichen).
  Ablage-Hinweis: großer Punkt in `systemOrange`.
- Oberfläche: Systemfarben und Akzentfarbe des Macs (hell/dunkel automatisch).
- Dock-Knopf (eingeklappt): Standard `#3B82F6`, pro Dock änderbar. DMG-Fenster: Blau `#007AFF` auf Weiß.

## Bauen
- Lokal: `bash build.sh` → baut, signiert, installiert nach /Applications, legt `Fertig/Nimble_v<Version>.dmg` an.
  Braucht nur die Command Line Tools (`xcode-select --install`), kein Xcode.
- GitHub Actions (`.github/workflows/build.yml`) baut bei jedem Push auf `main` auf macOS 27,
  signiert mit dem Zertifikat „Nimble Signatur“ (Secrets `NIMBLE_CERT_P12`, `NIMBLE_CERT_PASSWORD`)
  und hängt `Nimble_v<Version>.dmg` an das Release `v<Version>`, dazu dieselbe Datei als `Nimble.dmg`
  (fester Direkt-Link für die Webseite: `…/releases/latest/download/Nimble.dmg`, nicht umbenennen).
  `UpdateCheck` nimmt bevorzugt die Datei mit Versionsnummer.
- Branches: `main` ist Standard-Branch und immer der veröffentlichte Stand. Gearbeitet wird auf `nimble`;
  Release = Version + `Changelog.json` erhöhen, dann `git push origin nimble:main` (nur nach ausdrücklichem „Release“).
- Release vom eigenen Mac (Normalweg, seit Actions oft keinen Mac-Rechner bekommt – „not acquired by Runner“):
  App „Release“ (`Vibe-Coding/Release-Werkzeug`) → überträgt den Stand nach `main` und ruft `release-lokal.sh` auf.
  Das Skript macht dasselbe wie der Workflow, signiert mit „Nimble Signatur“ aus dem Anmelde-Schlüsselbund (einmalig
  per „Zertifikat einrichten“) oder aus einer `.p12` als Argument, prüft DMG + Signatur, fragt vor dem Hochladen,
  vergleicht die hochgeladenen Größen und legt `Nimble_v<V>.dmg` im Nimble-Ordner ab. Nur vom Besitzer auszuführen.
  Probelauf ohne Zertifikat/Upload: `NIMBLE_PROBE=1`. Der parallel startende CI-Lauf bricht dann mit „Release gibt es schon“ ab.
- Testfassung ohne Release: `gh workflow run build.yml --ref <branch>` → DMG als Artefakt am Lauf.
  Für Tests auf dem eigenen Mac immer diese signierte DMG nehmen. `build.sh` signiert anders und
  setzt die Freigabe „Bedienungshilfen“ zurück.
- Zertifikat „Nimble Signatur“ (selbst ausgestellt, bis 2036): Hash `1928a7bc…` steht in `Updater.requiredSignature`.
  Es liegt zusätzlich im Passwortmanager des Besitzers (`.p12` + Passwort). Ohne die Secrets bricht der CI-Lauf ab.
- Bei Tests oder Vorschau-Programmen: `DockStore.savingEnabled = false`, sonst werden echte Docks überschrieben.
- Version steht in `Info.plist` (`CFBundleShortVersionString` + `CFBundleVersion`). Build-Nummer ab 1.10 =
  Hauptversion × 1000 + Unterversion × 10 (1.10 → 1100, 1.11 → 1110, 2.0 → 2000); Updater und SelfInstaller vergleichen
  sie als Zahl, sie muss also immer steigen (weitere Testfassung derselben Version: letzte Stelle +1, z. B. 1251) (das alte Schema 1.9 → 190 hätte 1.10 und 2.0 vertauscht). Vor jedem Release
  (Push auf `main`) beide erhöhen und in `Changelog.json` einen Eintrag ergänzen (neueste oben, `type`:
  `neu` | `besser` | `behoben`, kurze Sätze für Nutzer, keine Technik). Der Workflow bricht ohne Eintrag ab und
  veröffentlicht keine Version doppelt. Aus `Changelog.json` entstehen „Was ist neu“ (`WhatsNew.swift`, aus dem
  App-Bundle) und die Release-Notizen. Dateinamen immer mit Versionsnummer.

## Wichtige Regeln für den Code
- **SDK-Eintrag im Binary:** SwiftPM schreibt sonst die Mindestversion (14.0) als „gebaut mit SDK“ ins Programm; macOS
  zeigt einer solchen App den Glas-Look (Liquid Glass) nicht. `Package.swift` setzt deshalb per Linker
  `-platform_version macos 14.0 27.0`. Die zweite Zahl = SDK des Build-Rechners (Runner `xcode-27`), nie höher.
  Prüfen: `vtool -show-build <Binary> | grep sdk`.
- SwiftPM, Swift-5-Sprachmodus. **Keine SwiftUI-Makros** wie `@State`, `@FocusState`, `@Observable`:
  Mit den Command Line Tools fehlt das Makro-Plugin. Stattdessen `ObservableObject`, `@StateObject`,
  `@ObservedObject`, `@Published`, `@AppStorage`, `Binding(get:set:)`.
- UI-Klassen sind `@MainActor`. In Timer- und NSEvent-Closures `MainActor.assumeIsolated { … }`,
  aus C-Callbacks und Hintergrund-Queues `Task { @MainActor in … }`.
- `NSAnimationContext.runAnimationGroup` innerhalb von `Task`s immer mit `completionHandler: nil`
  aufrufen (sonst greift die async-Überladung).
- Einstellungen: `AppConfig` in `Models.swift`. Neue Felder immer mit `decodeIfPresent` und Standardwert
  dekodieren, damit alte `docks.json` weiter laden. Daten liegen in `~/Library/Application Support/Nimble`.

## Aufbau (Sources/Nimble)
- `AppDelegate.swift` – Menüleisten-Menü (Einstellungen oben, dann nach Modulen gegliedert; einzelne Docks bewusst
  nicht aufgelistet – die haben ihr Rechtsklick-Menü), Fenster, Module ein/aus
- `SelfInstaller.swift` – läuft vor allem anderen: Quarantäne/App Translocation beheben, aus DMG installieren
- `DockController.swift` – Docks anlegen, Position, Auf-/Zuklappen, Tastenkürzel. Per Kürzel eingeblendete
  feste Docks sind „vorübergehend“ (`temporaryShown`): Klick daneben blendet sie aus, wie bei Pop-ups.
- `SettingsView.swift` – Einstellungen: „Alle Docks“ (gemeinsames Design) + pro Dock eine Wahl der
  Dock-Art (`DockKind` in `Models.swift`); es erscheinen nur die Optionen, die zur Art passen.
  `DockDetailView`: Dock → Inhalt (Apps zuerst; zugeklappt, sobald etwas drin ist, `ContentFold`) → Art → Anordnung → Design.
- `DockViews.swift` – DockPanel, Container, IconView (Symbol), Trenner
- Klick auf Symbol (nicht Ordner/Stapel): `IconView.flashClick()` (0,3 s Aufflackern). Startende Apps: `DockController.launching` (Pfad → Klickzeit) + `IconView.isLaunching` (Deckkraft-Puls per
  `CABasicAnimation`). Erst ab `launchPulseDelay` (0,4 s), Ende bei `isFinishedLaunching`, Fehler oder nach 30 s.
- `AppMenuSection.swift` – oberer Teil im Rechtsklick-Menü von App-Symbolen (Öffnen bzw. Ausblenden/Beenden, ⌥ Sofort
  beenden); wird bei jedem Öffnen neu gebaut, weil `itemMenu` nur beim Aufbau des Docks entsteht
- `DockFan.swift` – FanView: Stapel, Reihe, Kreis, Magnet-Effekt (Rahmen werden selbst gesetzt)
- `ClipboardController/-Store/-Panel/-SettingsView.swift` – Modul Zwischenablage (3 Spalten, #Kürzel). Links die
  Listen zeigen Bilder nur als Vorschaubild (`ClipboardStore.thumbnail(for:)`, ImageIO, längste Seite 600 px) – das volle
  Bild (`image(for:)`) nur für große Vorschau, Bearbeiten, Texterkennung. Pinnwand in Seiten (`ClipItem.page`, Namen in `pageNames`), Textbausteine werden im Fenster angelegt und bearbeitet
  (`ClipEditorView`), die Einstellungen enthalten nur Parameter. Ganz rechts die Spalte „Kürzel“ (`ShortcutSheet.swift`,
  auch als Kachel am Rand) mit den App-Sprüngen (`AppJump` in `ClipboardConfig`, Sprung in `AppJumper.swift`).
  Kürzel mit Maustaste (`HotKeyCombo.mouseButton`) fängt `MouseHotKeys.swift` per Event-Tap ab, Carbon nur Tasten.
  Maustasten (ab Nr. 2) gehen auch ohne ⌃⌥⇧⌘ (`isBareMouseButton`, Hinweis `bareMouseWarning` am `HotKeyRecorder`);
  die Umschalttasten müssen genau passen, also bleibt ⌘ + Mausrad-Klick frei. Tasten ohne Umschalttaste bleiben verboten (außer F-Tasten).
  Touchpad-Gesten als Kürzel (`HotKeyCombo.gesture` = `TrackpadGesture.rawValue`, `Trackpad.swift`): nur 3 Finger ↑↓←→,
  3- und 4-Finger-Tipp – Gesten, die macOS fest belegt, nie anbieten (MultitouchSupport liest nur mit, kann nichts
  verschlucken). `TrackpadListener` lädt die private Bibliothek per `dlopen`, läuft nur bei Gesten-Kürzeln oder Aufnahme,
  Neustart nach dem Ruhezustand. Erkennung rein rechnerisch in `TrackpadGestureRecognizer` (ohne Gerät prüfbar).
  Belegt macOS dieselbe Geste (`TrackpadSystemSettings`, nur lesen), warnt `gestureWarning` am `HotKeyRecorder`.
  Nimble hat kein Bearbeiten-Menü: ⌘V/⌘C/⌘X/⌘A/⌘Z in Feldern (auch im Suchfeld) reicht `ClipboardController.handleKey`
  selbst weiter (`performEdit`: Responder-Kette ab `panel.firstResponder`). Im Suchfeld gehören ⌘⇧←/→ dem Feld,
  ⌘←/→ nur bei leerem Feld der Seitenwechsel. ⌘⌫ löscht nie ohne Rückfrage: mit Suchtext Text im Feld, bei leerer
  Suche `confirmDelete` (Rückfragen über `askToDelete`). Verlauf: Tages-Überschriften (`DayHeader`), Zeile nur Uhrzeit,
  feste Pins ohne Zeitangabe;
  Papierkorb-Menü in der Fußzeile → `confirmClear` → `ClipboardStore.clearHistory(pictures:)` (Pins bleiben).
  Prüfprogramm: `ClipboardController(dockStore:store:testMode: true)` mit Testordner – `open()` ohne `sync()`,
  also ohne Abhören der echten Zwischenablage, ohne Kürzel und globale Tasten-Beobachtung.
- `FileShelf.swift` – Ablage für Dateien, eigenes Modul `ModulesConfig.shelf` (ohne gespeicherten Wert = wie
  `clipboard`, damit beim Update nichts anspringt; geht auch allein; ⌘X im Finder hängt daran, Einrichtungs-Schritt
  `.shelf`; Einstellungen liegen weiter in `ClipboardConfig.shelf`/`finderCut`): `ShakeDetector` erkennt Schütteln beim Ziehen
  über einen globalen Maus-Monitor + `NSPasteboard(name: .drag)`; die Ablage hält nur Datei-Verweise (`ShelfConfig`).
  Aktionen (nur Rechtsklick, für die Auswahl) in `ShelfWork.swift`: ZIP per `ditto`, Bilder per ImageIO, PDF per PDFKit,
  „Transkript erstellen“ für Ton/Video (`FileShelf.transcribe` → `Transcript.transcribeFile`; Text neben dem Original,
  sonst im Arbeitsordner; Original bleibt in der Ablage, kein Rückgängig), „Text kopieren“ für Textdateien,
  Ergebnisse im Cache-Ordner `Ablage`, zurücknehmbar (`ShelfUndoStep`, löscht nur im Cache-Ordner). Herausziehen nach
  `ShelfConfig.dragOut` (`FileShelf.operationMask`): macOS legt die erlaubten Arten fest, sobald der Zeiger Nimble
  verlässt, das Ziel ist dann noch unbekannt. Nach außen deshalb immer `.copy` mitgeben (sonst lehnen ChatGPT, Claude,
  Browser ab), „Verschieben“ = `[.move, .copy]`; nur innerhalb von Nimble reines `.move`. Kein Raten am Fenster unter der Maus. Anzeige `ShelfConfig.indicator`: orangener Punkt am Nimble-Symbol (`AppDelegate.showShelfDot`), eigenes Menüleisten-Symbol oder nichts; Kürzel `hotKey` (Gruppe „shelf“). Vorschau ist ein eigenes Fenster (`ShelfPreviewWindow`), nicht `QLPreviewPanel`.
- `FinderCut.swift` – ⌘X/⌘V im Finder (Event-Tap, „Bedienungshilfen“): ⌘X → ⌘C + Vormerken, ⌘V → ⌥⌘V, solange die
  Zwischenablage unverändert ist. Nicht bei Fokus in Textfeldern. Schalter `ClipboardConfig.finderCut`.
- `DockLinks.swift` – Links als Dock-Einträge (`DockItemKind.link`, Adresse steht in `path`): Symbol zeichnen (`LinkIcon`),
  eigene Bilder in `~/Library/Application Support/Nimble/icons`, Editor (`LinkEditorView`, `LinkEditing.shared`).
- `TextTools.swift` – Text-Aktionen (`TextAction`) und Texterkennung (`TextRecognizer`, Vision, offline)
- `ImageEditor.swift` – Bildbearbeitung (`ImageEditorWindow`, `EditorCanvas`, `MarkRenderer`), angeheftete Bilder
  (`PinnedImageWindow`). Werkzeuge mit Einstellungen (`EditTool.hasStyle`) haben ▾ am Knopf (`EditorToolButton.setMenu`: Klick auf ▾, zweiter
  Klick, Rechtsklick → `toolMenu`). Stärke-Stufe + Deckkraft in `ToolStyle` – wie die Farbe gemeinsam für alle
  Zeichenwerkzeuge (UserDefaults `editor.style.shared`), nur der Radiergummi eigen (`editor.style.eraser`); Knopf neben
  der Farbe (`styleButton`) zeigt Strich in Farbe/Stärke/Deckkraft. Alle Markierungen liegen in `MarkRenderer.draw` auf einer Transparenz-Ebene über dem Bild;
  der Radiergummi (`.eraser`) zeichnet dort mit `.destinationOut` und Deckkraft = wie stark radiert wird – das Bild
  selbst wird nie verändert, ⌘Z nimmt einen Radier-Strich zurück. Markierung mit Deckkraft < 1 in eigener Ebene
  (Überlappungen in einer Markierung bleiben gleich hell). Markierungen in Bildpixeln, Export in Originalauflösung mit gleicher DPI.
- `FrozenScreenshot.swift` – Bildschirmfoto auf eingefrorenem Bildschirm (`ScreenshotConfig.freeze`, Standard an):
  Standbild je Bildschirm per `SCScreenshotManager`, darüber `FrozenWindow` (`NSPanel` mit `.nonactivatingPanel`: wird ohne App-Aktivierung
  Schlüsselfenster – nur so greifen Fadenkreuz und esc; Bild als Ebene, nur die Auswahl zeichnet neu – `needsDisplay` deshalb an `FrozenWindow.overlay`, nie an `contentView`), Auswahl/Leertaste-Fenster/esc in `FrozenSelection`, Ausschnitt in voller Auflösung (`FrozenScreen.crop`).
  Ohne Freigabe oder bei Fehler Rückfall auf `screencapture -i`.
- `ScreenCapture.swift` – Bildschirmfoto per `screencapture -i` (Freigabe „Bildschirmaufnahme“) und `ScreenshotWatcher`
  (übernimmt macOS-Bildschirmfotos aus dem Ablageordner in den Verlauf). Einstellungen: `ScreenshotConfig`.
- Ordnersymbole in Docks nehmen Dateien auf (`IconView.folderDrop`), sonst geht ein Drop ans Dock.
- `AppConfig.docksLocked` sperrt alle Docks (Standard seit 1.9, Config-Version 4): Ziehen bewegt das Dock, kein
  Umsortieren/Herausziehen/Entfernen; Hinzufügen (Drop aus dem Finder, Menüs) geht auch gesperrt. „Symbole anordnen“
  (`DockController.startArranging`) entsperrt vorübergehend, Symbole wackeln (`IconView.isWiggling`), nach
  `relockAfter` ohne Maus an den Docks wieder gesperrt. Der Schalter in den Einstellungen entsperrt dauerhaft (`stopArranging`).
- Anordnung je Bildschirm-Aufbau: `AppConfig.screenLayouts` (`ScreenLayout`/`DockPlacement` in Models.swift, Rechnung in
  `ScreenSetup`, Screens.swift). `DockController.rememberLayout` nach jedem `sync` – nie, solange ein Bildschirmwechsel
  noch aussteht (sonst landen alte Lagen beim neuen Aufbau). `switchLayoutIfNeeded` in `screensChanged`.
- Einstellungs-Hinweise: `Hint(kurz, more: ausführlich)` – ein Satz, der Rest hinter „?“ (`MoreButton`). In Form-Fußzeilen
  immer `Hint` statt `Text` (setzt `.multilineTextAlignment(.leading)`). `SliderRow` ohne `step` (keine Striche).
- `GuideView.swift` – Anleitung (Reiter „Anleitung“, Kapitel in `GuideContent`, Sprung per `Guide.open("kapitel")`).
  Bei neuen Funktionen die Anleitung mit ergänzen.
- `Macros.swift`/`MacroRunner.swift`/`MacroSettingsView.swift` – Modul Makros (`ModulesConfig.macros`, anfangs aus; Daten in
  `AppConfig.macros`). Feste Regeln: kein ↩, keine Skripte, keine `file:`-Links; vor jeder Eingabe prüft `checkTarget`, ob
  noch dieselbe App vorne ist. Slack-Vorlage (`Macro.slack`) erzeugt ihre Schritte selbst, „Schritte anpassen“ löst sie in
  `ownSteps` auf. `FieldFinder.swift` setzt den Cursor ins Eingabefeld (Schritt `.focusField`, linkes unteres `AXTextArea`;
  Chromium-Apps brauchen dafür `AXManualAccessibility`): In Slack liegt der Fokus sonst oft auf einer Nachricht oder im Thread,
  und getippte Buchstaben wären Kurzbefehle. `deliver` prüft danach an Textlänge/Cursor, ob etwas ankam, und wechselt sonst den Weg
  (`MacroRoute`). Unbekannte Schritte (`.unknown`) stoppen das Makro. Prüfprogramme ersetzen `MacroRunner.io` (`MacroIO`),
  dann wird nichts getippt. Doppelte Kürzel: `AppConfig.hotKeyOwner`.
- Makro-Kacheln in Docks sind Links mit der Adresse `nimble-makro:<ID>` (`DockItem.isMacro`). Keine neuen Werte in
  `DockItemKind`/anderen Pflicht-Enums ergänzen: Ältere Versionen lesen `docks.json` sonst gar nicht mehr und fangen leer an.
  Name kommt vom Makro (`AppConfig.updateMacro`), Löschen räumt die Kacheln mit weg (`removeMacro`).
- `EditKeys.swift` – ⌘V/⌘C/⌘X/⌘A/⌘Z in Textfeldern des Einstellungsfensters (kein Bearbeiten-Menü); neue Fenster mit
  Textfeldern brauchen `EditKeys.install(for:)`.
- `MicMenu.swift` – Modul Mikrofon (`ModulesConfig.mic`, anfangs aus): nur ein Symbol (`mic.fill`, Vorlage, ohne Text/Punkt) in
  der Menüleiste; das Menü wird bei jedem Öffnen aus CoreAudio gebaut (`MicAudio.devices`): aufnehmend = hell mit App-Namen
  (Prozess-Objekte `kAudioHardwarePropertyProcessObjectList`, Hilfsprozesse über die verantwortliche App), sonst ausgegraut;
  gefüllter Kreis = Toneingabe von macOS, Klick stellt sie um, Regler = Eingangslautstärke. Kürzel `AppConfig.micHotKey` (Standard ⌃⌥M, Gruppe „mic“, Feld unter Allgemein):
  `MicMenu.open` → `performClick` am Symbol, ist es verdeckt (`isOnScreen`: Kamera-Aussparung, aus dem Bild) eigenes `NSMenu`
  per `popUp` an der Maus (das Menü des Symbols dort schloss sich manchmal sofort). Keine Mikrofon-Freigabe, kein
  Pegel (der würde das Mikrofon öffnen: oranger Punkt, AirPods im Telefon-Modus). Prüfprogramme nie `setDefaultInput`/`setVolume`.
- `MenuBarStats`, `SystemStats` – Modul Systemwerte: CPU, GPU, RAM, freier Speicher, Akku, Lüfter in der Menüleiste
- Modul Bildschirmaufnahme (ab macOS 15, `modules.recorder`, anfangs aus; `RecorderConfig`):
  `ScreenRecorder` (Ablauf: Freigaben → `RecordSelection` → Countdown → `RecordingEngine` → `RecordingFiles.finish`,
  Pause, Höchstdauer, Wachhalten per IOPMAssertion, Wiederherstellen beim Start), `RecorderUI` (Auswahl, leuchtender
  `RecordingFrame`, `RecordingPill`; Leisten sind über `WindowDragArea` hinter dem Inhalt verschiebbar – `isMovableByWindowBackground` allein greift bei SwiftUI nicht; die Auswahl-Leiste rückt aus der Markierung, `RecordingPill` passt seine Größe bei jeder Modelländerung an; Klick aufs Quellen-Symbol = stumm, ▾ = anderes Mikrofon), `RecordingEngine` (ScreenCaptureKit → Roh-`.mov` mit Fragmenten alle 2 s, Bild +
  Systemton + Mikrofon getrennt; mit Bearbeitungsfenster `hidesCursor` = ohne Zeiger), `PointerTrack.swift`
  (`PointerRecorder` schreibt Mausweg, Zeigerform (`NSCursor.currentSystem`) und Klicks mit, Pausen herausgerechnet;
  Begleitdatei `<Vorlage>.zeiger`; `PointerCompositor` zeichnet Pfeil/Zeigepunkt/Klick-Kreise in Vorschau
  (`AVPlayerItem.videoComposition`) und Export (`AVAssetReaderVideoCompositionOutput`) gleich ein), `RecordingFiles` (Fertigstellen: Bild umverpacken, Ton gemischt + getrennte
  Spuren ausgeschaltet), `VideoEditor` (Modell + Fenster), `VideoEdit.swift` (reine Schnitt-Rechnung: `EditState` mit `removed`/`cuts`/`muted`/`frozen`
  in Originalzeit, `EditTimeline` rechnet Original ↔ Ergebnis um), `VideoTimeline.swift` (Zeitleiste als NSView: Lineal,
  Bildspur, je Tonquelle Wellenform; Maße in `TimelineMetrics`, die Spurnamen in SwiftUI nutzen dieselben),
  `VideoEditorViews.swift` (Leisten, Spurnamen, `ExportSidebar`; Mindestgröße 920 × 600 per `.frame(minWidth:minHeight:)` in
  `VideoEditorView` – ein `minSize` am Fenster überschreibt SwiftUI; beide Bereiche `.clipped()`). Vorschau und Export bauen dieselbe Zusammenstellung
  (`makeComposition`); jede Bearbeitung baut die Vorschau neu, die Abspielposition bleibt an derselben Originalstelle.
  Ein Klick wählt genau die angeklickte Spur; S schneidet alle Spuren. Bild: ⌫ löscht Zeit (Bild und Ton), „Standbild“
  dehnt genau ein Bild (Lage per `makeSampleCursor`, Bildzeiten sind unregelmäßig) – Ton läuft weiter. Ton: ⌫ (oder Rechtsklick) macht
  nur diese Tonspur still – bewusst ohne Knopf; ganz stumm über das Lautsprecher-Symbol an der Spur.
  Die Linie folgt dem Player nur beim Abspielen (`playerMoved`).
  Nur Ton (`RecorderConfig.Mode.audio`): kein Rahmen, keine Auswahl, `RecordingEngine.Options.audioOnly` (keine Bildspur,
  Datei beginnt mit dem ersten Ton-Stück, ScreenCaptureKit läuft mit 64 × 36 und 1 Bild/s, Bilder verworfen),
  `RecordingFiles.finish` → `.m4a` („Tonaufnahme …“, gemischt + getrennte Spuren ausgeschaltet), kein Editor (braucht Bild).
  Fertig-Leiste: „Transkript“ (+ ▾ Sprache) → `ScreenRecorder.transcribe`. Wiederherstellen erkennt Ton-Rohdateien an
  fehlender Bildspur (`RecordingFiles.hasVideo`).
  iPhone (`RecorderConfig.Mode.iphone`, `PhoneCapture.swift`): wie QuickTime – `Phones.enable()` setzt
  `kCMIOHardwarePropertyAllowScreenCaptureDevices`, danach meldet macOS angesteckte, entsperrte Geräte als `AVCaptureDevice`
  (`.external`, Bild+Ton `.muxed`, `modelID` „iOS Device“). Braucht Kamera-Freigabe (`NSCameraUsageDescription`), keine
  Bildschirm-Freigabe. `PhoneSource` = eine `AVCaptureSession` für Vorschau (`PhonePreview`, verschiebbar, dreht mit),
  Ton am Mac (`AVCaptureAudioPreviewOutput`) und Aufnahme: `RecordingEngine` hängt mit `Options.phone` eigene Ausgänge an
  dieselbe Sitzung (alle Verbindungen ausdrücklich, Mikrofon als zweiter Eingang), Zeiten per `hostTime` in Rechnerzeit.
  Bildspur erst mit dem ersten Bild (`framesFromFirst`, gerade Größe), gedrehte Bilder per CoreImage eingepasst (`fitted`).
  Die Auswahl öffnet die Quelle und reicht sie per `RecordChoice.phone` an `ScreenRecorder` weiter (kein Neustart des Geräts).
  Prüfprogramme öffnen nie ein echtes iPhone (nur `Phones.devices` zählen); Kern mit `Options.sizeFromFirstFrame` testen.
  Die Sitzung nur über `PhoneSource.configure` umbauen (läuft wie `start`/`stop` auf der Warteschlange `control`) –
  Anhalten der Vorschau und Abbauen der Aufnahme-Ausgänge gleichzeitig ließ AVFoundation abstürzen (1.21).
  Fingertipps (Editor): `EditState.taps` (Originalzeit, Ort 0…1 oben links, sichtbar `Tap.duration` = 0,7 s), gesetzt
  über `TapLayerView` (NSView über der Vorschau, Bildlage wie `.resizeAspect`): Klick = Tipp an der Abspielposition,
  Klick auf sichtbaren = entfernen, Ziehen = verschieben, alles über `commit` (⌘Z). Gezeichnet in `PointerScript.drawTaps`
  (gleicher Zeichner für Vorschau und Export; `videoComposition` auch ohne Mausweg, sobald Tipps da sind), Größe
  `PointerScript.tapRadius(for:)`, Farbe = `pointerHex`. Punkte unten in der Bildspur (`VideoTimeline.drawTaps`).
  Unschärfe (Editor): `EditState.covers` (`Cover` in VideoEdit.swift: Originalzeit, Größe 0…1, `path` = Mitte je Zeitpunkt,
  `look` blur/black), gezeichnet als Erstes in `PointerScript.drawCovers`. Erst weichzeichnen, dann `CIPixellate`, dann wieder
  weichzeichnen – CIPixellate allein mittelt nicht. Im Zweifel mehr verdecken: `lookAhead` deckt bei Bewegung die Orte
  der nächsten 0,25 s mit ab, im Standbild gilt zusätzlich die Lage des ersten Bilds. `TapLayerView`: aufziehen = neuer Bereich
  (3 s), Klick auf leere Stelle bleibt Fingertipp (mit gewähltem Bereich nur Auswahl aufheben); „Halten“ = `beginFollow`/
  `moveFollow`/`endFollow`, 30 Punkte/s, ein ⌘Z-Schritt; solange zeichnet nur die Fläche, nicht der Player. Balken in der Bildspur
  (`VideoTimeline.coverBars`). Ändert sich nur Gezeichnetes (`EditState.withoutDrawing` gleich), baut `apply` die Vorschau nicht neu.
  `Transcript.swift` (Transkript, ab macOS 26: `SpeechTranscriber`/`SpeechAnalyzer`, je Tonquelle der Zusammenstellung
  einzeln abgeschrieben – Mikrofon = „Ich“, Systemton = „Andere“; `ReaderInputs` liest erst auf Anfrage, Stücke mit
  `bufferStartTime`; fehlendes Sprachmodell lädt macOS nur nach Rückfrage). `ExportOptions.Format.txt` = Transkript.
  Dateiname: Feld „Name“ über dem Export-Knopf (`VideoEditModel.fileName`, leer = `suggestedName`); `chosenName` über
  `RecordingFiles.safeName` (kein „/“ „:“, keine Endung, kein Punkt vorn), gilt für Export, Sofort sichern und Transkript,
  immer `uniqueURL`. Schreibt man im Feld, lässt `VideoEditorWindow.handle` alle Kürzel durch (⌘V/C/X/A/Z über
  `ClipboardController.editAction`, ↩/esc beenden die Eingabe).
  „Sofort sichern“ (`saveAsRecorded`): unveränderte Vorlage per `copyItem` in den Zielordner (APFS-Klon, sofort), ohne
  Zeiger. Schließen fragt, solange kein Video gesichert ist (`videoSaved` – Ton/Transkript zählen nicht).
  Lautstärke je Tonquelle 0–400 % (`AudioGain.swift`): bis 100 % `setVolume`, darüber `MTAudioProcessingTap`
  (Verstärkung + sanfter Begrenzer, Decke 0,98) – `setVolume` > 1 ist nicht dokumentiert, in der Vorschau wirkungslos
  und im Export hart abgeschnitten. Die fertige Mischung im Export begrenzt `AudioGain.limitMixed` (über `pump(adjust:)`).
  Regler: Mitte = 100 %, rechte Hälfte logarithmisch.
  Lautstärke je Ton-Teil: `EditState.levels` (`AudioLevel`: Faktor + Ein-/Ausblenden, am Teil in Originalzeit; ein Schnitt
  teilt die Einstellung per `splitLevels`). `EditTimeline.levelSpans` → `AudioGain.parameters(…, spans:)`: Lautstärke-Rampen
  der Mischung, darüber ein Abgriff mit der höchsten Verstärkung – er sitzt hinter der Lautstärke (`PostEffects`), Rampen
  sind deshalb durch diese Verstärkung geteilt. Zeitleiste: Linie (Mitte = 100 %, offene/geschlossene Hand), Punkte an den
  Enden = Blenden; Ziehen ändert nur die Mischung (`updateLevel`, kein Neuaufbau), ⌘Z als ein Schritt (`begin/endLevelEdit`).
  Prüfprogramm-Stimmen: `say -v Anna` / `-v Markus` (nicht „Eddy“ – die erkennt macOS kaum).
  `RecordingExport` (abbrechbar: Task-Abbruch → `reader.cancelReading()`, Ziel wird gelöscht; × im Fortschritt/esc → `cancelExport`) (`ExportOptions`: MP4/MOV mit Auflösung + Qualität oder nur Ton M4A/WAV – kein MP3, macOS hat
  keinen MP3-Encoder). Aufgenommen wird in hoher Qualität; nach der Aufnahme liegt eine Vorlage im Arbeitsordner
  (`isDraft`) und das Fenster öffnet sich. Schließen nach Export löscht Vorlage + `.zeiger`, ohne Export wird gefragt
  (weiter bearbeiten/verwerfen – kein „Original sichern“, die Vorlage hat keinen Zeiger). Beim Start öffnet das
  Wiederherstellen Vorlagen mit `.zeiger` wieder im Fenster, übrige legt es in den Zielordner.
  Höchstdauer: `ScreenRecorder.askAboutLimit` zeigt `LimitQuestion` in der Leiste (Größe der Roh-Datei, Schätzung nach
  Verbrauch je Sekunde, freier Platz); Aufnahme läuft weiter, „Weiter“ schiebt `limitAt` um `maxMinutes`, ohne Antwort
  nach `LimitQuestion.answerTime` (5 Min.) sichern. Keine modale Abfrage – die stünde im Video und hielte die Zeitgeber an.
  Stumm während der Aufnahme (`RecordingEngine.setMuted`): Stücke werden durch Stille gleicher Länge ersetzt
  (`AudioSamples.silence`), nie weggelassen. Mikrofonwechsel per `stream.updateConfiguration`; Stücke in anderem Format
  rechnet `normalizedMic` auf das Format des ersten Stücks um, Lücken > 0,1 s füllt `fillSilence` mit Stille.
  Regeln: Pausen nach **Zeitstempel** herausnehmen, nicht nach Ankunft (AAC hängt Lücken sonst aneinander → Bild und
  Ton laufen auseinander). Aus der Aufnahme nur die eigenen Rahmen-/Leisten-/Symbolfenster ausnehmen (`excludingWindows`),
  nicht ganz Nimble – Docks sollen im Video bleiben. Getrennte Spuren erkennt der Editor an „ausgeschaltet“ + Kanalzahl
  (1 = Mikrofon), nicht an Metadaten (MP4 verwirft QuickTime-Kommentare).
  Tonpegel: `AudioLevels` (eigenes ObservableObject, zehnmal pro Sekunde – nicht ins Leisten-Modell, sonst wird die
  Leiste ständig neu vermessen), `LevelWave` (dB-Skala −50…0). `MicMonitor` hört in der Auswahl mit (nichts wird
  gespeichert) und gibt das Mikrofon in `close()` synchron frei, bevor die Aufnahme es öffnet. Prüfprogramme öffnen
  das echte Mikrofon nie (Mikrofon aus, Pegel künstlich). Gesicherte/exportierte Videos melden sich per
  `.nimbleVideoSaved`; `ClipboardStore.addVideo` legt nur ein Vorschaubild ab (`kind: .video`, `text` = Pfad) –
  Entfernen aus dem Verlauf löscht nie die Videodatei. `ClipboardStore(folder:)` für Prüfprogramme.
  Zwischenablage öffnen per Doppeltipp (`DoubleTapDetector`, `ClipboardConfig.doubleTapKey`: "ctrl"/"option"/"shift"
  über flagsChanged oder ein Buchstabe über keyDown, nil = aus; ersetzt
  das alte `controlTap`, das nur noch beim Lesen alter Einstellungen zählt). ⌫ zum Löschen der zwei Buchstaben nur,
  wenn laut Bedienungshilfen ein Textfeld den Fokus hat – sonst könnte ⌫ z. B. eine ausgewählte Mail löschen.
  (`Fans.swift`: SMC nur lesend, Prozent = Lage zwischen kleinster und größter Drehzahl, `KeyData` mit ausdrücklichen Füllbytes = 80 Byte, sonst liefert jeder Schlüssel nichts)
- `ModulesView.swift` – Reiter „Allgemein“ und die Einrichtung beim ersten Start (`SetupView`: Willkommen, Module,
  Zwischenablage, Ablage, Berechtigungen, Fertig – bewusst ohne Docks, das hat Neue verwirrt; überspringbar, `AppConfig.setupDone`)
- `PinTransfer.swift` – Pins exportieren/importieren (`PinExport`, JSON mit Bildern als Base64, nie der Verlauf)
- Einstellungen: Reiter Allgemein, Docks, Zwischenablage, Ablage (`ShelfSettingsView`), Aufnahme, Systemwerte, Anleitung.
  Keine TabView: `TabBar` (NSSegmentedControl mit `segmentDistribution = .fit`, nicht der SwiftUI-Picker – der macht jeden
  Reiter so breit wie den längsten und ragt mit sechs Reitern über das 800-pt-Fenster) + `PageStack` – jede Seite in eigenem NSHostingView, einmal gebaut (kurz nach
  dem Öffnen vorgebaut), danach nur `isHidden`. Darum muss jede Seite ihre Daten selbst beobachten, und der
  gewählte Reiter liegt in `SettingsSelection.tabState` (eigenes Objekt) – sonst baut ein Wechsel alle Seiten neu,
  die `SettingsSelection` beobachten, und die Glas-Markierung ruckelt. `@Published` nur bei echter Änderung setzen.
  Hilfe: „?“ oben rechts neben der Reiterleiste öffnet das Anleitungskapitel zum Reiter (`Tab.guideSection`) – keine
  eigenen „Anleitung öffnen“-Knöpfe in einzelnen Seiten.
  Optionen nur zeigen, wo sie wirken (siehe `StyleEditor`: `titleApplies`, `cornersApply`, `spacingApplies`).
- `AppFinder.swift` – „macOS-Dock aufteilen“ (nur auf Knopfdruck): Apps aus dem macOS-Dock → Gruppen (`AppGroup`),
  jede Gruppe eine sichtbare Leiste (`placeAsBars`: reihum links/rechts/oben/unten auf dem Bildschirm unter der Maus,
  je Rand als Block gemittelt; vorhandene sichtbare Docks bleiben frei, Überzähliges kommt in eine Reihe weiter innen,
  Symbole bleiben gleich groß). Größen kommen aus `DockController.barSize` (gleiche Regeln wie `rebuild`, mit Titel) –
  Platzierung nie mit eigener Formel rechnen. Bildschirm-Helfer: `Screens.swift` (`underMouse`, `mainVisibleFrame`).
  Nur unter Einstellungen → Allgemein (`DockSplitCard`). Solche Docks tragen `fromSplit`, „Zurücksetzen“ entfernt genau diese.
  Erster Start legt bewusst keine Docks an.
- `SettingsTransfer.swift` – Einstellungen sichern/laden (`NimbleBackup`, JSON) und zurücksetzen
- `CrashReport.swift` – Absturzbericht: liest beim Start die neueste `~/Library/Logs/DiagnosticReports/Nimble-*.ips`
  (Bundle-ID muss passen, höchstens 14 Tage alt, jede nur einmal – `crashReportSeen` in UserDefaults), fasst nur Technik
  zusammen (Version, macOS, Modell, Art, Ausnahme-/Absturz-Stapel, Nimble-Stellen anderer Threads ohne Programmstart;
  `/Users/<name>` → `~`) und bietet „Auf GitHub melden“ (vorausgefülltes Issue, < 8000 Zeichen) oder „Kopieren“ an.
  Nie automatisch senden. Später: Anleitung → „Absturz melden …“. Prüfprogramm: `CrashReport.folder` auf einen Testordner.
- `UpdateCheck.swift` – Update-Suche über GitHub Releases (`UpdateCheck.repo`), Download der DMG, dann `Updater.install`.
  Abschnitt „Updates“ im Reiter Allgemein. Releases müssen veröffentlicht sein (kein Entwurf/Vorabversion) und eine `.dmg` tragen.
- `Updater.swift` – Update aus Datei (ersetzt die App aus einer DMG). Installiert nur Apps mit dem
  Zertifikat „Nimble Signatur“ (Hash in `requiredSignature`). Wird das Zertifikat ersetzt, Hash dort mitändern.
- `Installer/` – DMG-Fenster (Hintergrundbild per `hintergrund.py`, `Hilfe.txt`, dmgbuild-Einstellungen)

## Roadmap
`ROADMAP.md` – offene Verbesserungen in Arbeitsreihenfolge. Erledigtes abhaken und die Version dazuschreiben.

## Vorlieben des Besitzers
- Ruhige, weiche Animationen; kein Gezappel, kein „Schnickschnack“. Stapel nur als Reihe oder Kreis.
- Erst bauen und ausliefern, wenn es kompiliert; Fehler im CI-Log prüfen (`gh run view --log`).
