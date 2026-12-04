---
name: verify
description: Nimble-Änderungen an Docks/Einrichtung im laufenden Code prüfen – echte Dock-Fenster, leere Testdaten, ohne die installierte App oder echte Daten anzufassen.
---

# Nimble prüfen (Docks, Einrichtung, Aufteilen)

Nie `build.sh` (installiert nach /Applications) und nie die installierte App starten/beenden.
Stattdessen ein Prüfprogramm im Scratchpad, das alle Quellen außer `App.swift` verlinkt:

```bash
D=<scratchpad>/verify; mkdir -p $D/Sources/V $D/out
for f in <repo>/Sources/Nimble/*.swift; do b=$(basename "$f"); [ "$b" = App.swift ] || ln -sf "$f" $D/Sources/V/$b; done
cp <repo>/.claude/skills/verify/main.swift $D/Sources/V/main.swift
# Package.swift: swift-tools 5.9, macOS 14, executableTarget "V" mit path "Sources/V"
cd $D && swift build && .build/debug/V <setup|title|big|own|twice|magnet> out
```

`main.swift` setzt `DockStore.shared.savingEnabled = false` und `config = AppConfig()` (lädt nichts aus
~/Library), startet den echten `DockController`, zeigt die echte `DockSplitCard(inSetup: true)` in einem
Fenster und klickt „macOS-Dock aufteilen“ per Mausereignis (`win.sendEvent`). Danach misst es die echten
`DockPanel`-Rahmen (am Rand, im Bildschirm, keine Überlappung) und speichert die Karte als PNG.

## Stolpersteine
- SwiftUI-Knöpfe sind keine `NSButton`, und der Bedienungshilfen-Baum entsteht erst mit einem externen
  Client – deshalb Mausereignis an das Fenster schicken.
- `screencapture` scheitert ohne Bildschirmaufnahme-Recht des Terminals; Belege sind die Fensterrahmen
  und das Karten-PNG (`cacheDisplay`).
- Platziert wird auf dem Bildschirm unter der Maus (`NSScreen.underMouse`); das Prüfprogramm misst denselben.
- Die Docks erscheinen ~3 s auf dem echten Bildschirm; Kürzel ⌃⌥1… kollidieren mit einer laufenden Nimble
  (harmlos, Registrierung schlägt still fehl).
- Inhalt kommt aus dem echten macOS-Dock (nur gelesen) – Fälle mit vielen Apps je Thema sind so nicht
  erreichbar; dafür die Rechnung mit festen Docks über `AppFinder.placeAsBars(…, avoiding:, screen:)` prüfen und
  die Größe gegen einen echten `NSStackView` (Titel + `IconView`s) vergleichen, nie gegen eine eigene Formel.
- Mit Magnet-Effekt (`magnet`) sind die Fenster größer als die Leiste (Platz zum Wachsen) – das ist gewollt.

## Bildschirmaufnahme prüfen

**Echte Aufnahme zuerst:** `CGPreflightScreenCaptureAccess()` im Prüfprogramm abfragen – ist sie `true` (war
sie hier), den ganzen Ablauf durchspielen: `config.recorder` mit `folder` = Scratchpad, `openEditor = false`,
`countdown = false`, `microphone = false` (sonst fragt macOS den Besitzer nach dem Mikrofon), `lastArea` setzen,
`ScreenRecorder.shared.toggle()`, ↩ per `NSApp.postEvent` an das `SelectionWindow`, einige Sekunden warten,
`ScreenRecorder.shared.stop()`, bis `state == .idle` warten, dann Spuren/Länge der mp4 messen und die Datei löschen
(sie zeigt den echten Bildschirm). `RecordingFiles.leftovers()` muss danach leer sein. Mikrofon prüft nur die
signierte Fassung beim Besitzer.
Zusätzlich (auch ohne Freigabe):
- **Aufnahme-Kern:** `RecordingEngine(filter: nil, …)`, `prepareWriter()`, dann künstliche Bilder/Töne mit
  `engine.onQueue { engine.ingest(video:at:) / ingest(audio:mic:) }` in Rechneruhr-Zeit (`CMClockGetHostTimeClock`).
  Ton **lückenlos** wie ein echter Strom erzeugen (Stücke à 1024 Samples, nicht verschachteltes Float32 per
  `CMAudioSampleBufferCreateWithPacketDescriptions` + `CMSampleBufferSetDataBufferFromAudioBufferList`) – selbst
  gebaute Puffer mit anderer Form lassen den Writer mit -16122 scheitern und täuschen einen Fehler im Kern vor.
  Danach `RecordingFiles.finish` und Spuren/Längen prüfen (Bild ≈ Ton, Pause herausgerechnet).
- **Auswahl/Rahmen/Leiste:** `RecordSelection` zeigen, Maus per `win.sendEvent(NSEvent.mouseEvent …)`, Tasten per
  `NSApp.postEvent` (lokale Monitore sehen nur Ereignisse aus der Schlange). Danach den Block verlassen und per
  `asyncAfter` weitermachen – ein `RunLoop.main.run(until:)` im selben Block stellt die Taste nicht zu. Objekte mit `[weak self]` im
  Prüfprogramm global festhalten, sonst sind sie weg, bevor das Ereignis ankommt.
- **Editor/Export:** `VideoEditorWindow.open(kopie, isDraft: true)` mit einer fertigen Test-mp4 und
  `config.recorder.folder` auf einen Scratchpad-Ordner (sonst landen Exporte auf dem Schreibtisch).
  `model.markStart/markEnd/removeSelection`, `model.options = ExportOptions(…)`, `model.export()`, warten bis
  `exportProgress == nil`, dann Dauer/Spuren/Bildgröße der Datei messen. `performClose` → Vorlage muss weg sein.
- **Zeiger/Standbild:** Prüfpaket mit macOS 15 (wegen `RecordingEngine`). Neben die Vorlage eine künstliche
  `PointerTrack` legen (`track.save(for: vorlage)`, Zeigerbilder aus `NSCursor.arrow`), dann `model.pointerStyle`/
  `pointerHex` setzen, exportieren und Bilder per `AVAssetImageGenerator` (Toleranz 0) an Klick-/Standbild-Zeiten
  prüfen; Vorschau per `AVPlayerItemVideoOutput` am `player.currentItem`. Zeigerfarbe kann systemweit eingestellt
  sein (Bedienungshilfen) – ein oranger Pfeil ist dann richtig.
- **Neuer Editor (Zeitleiste):** Testvideo mit `RecordingEngine` erzeugen (Systemton 2ch, Mikrofon 1ch, wechselnde Farben),
  dann `VideoEditorWindow.open(kopie, isDraft: true)`. Schnitte per Taste „s“ (`NSApp.postEvent`, Schritte per `asyncAfter`),
  Klicks per `win.sendEvent` in den `TimelineView` (Spurhöhen aus `TimelineMetrics`). Prüfen: `m.timeline.segments(lane:)`,
  `m.state.muted`, Länge der Vorschau, exportierte Datei (Länge, RMS des Tons in Zeitfenstern – still = 0).
  `cacheDisplay` zeichnet die Zeitleiste richtig, SwiftUI-Teile aber hell auf Weiß; `ImageRenderer` zeigt die Anordnung,
  AppKit-Knöpfe nur als Platzhalter. Glas (`glassEffect`) ist in beiden unsichtbar.
- **Dock-Einstellungen/Menüs:** Kacheln (`KindTile` mit `hovered: .constant(true)`), `DockMiniature`, `KnobShape` per
  `ImageRenderer`; `DockHandleView` per `cacheDisplay`. Mit echten App-Symbolen wird das ganze Bild grau (Renderer,
  nicht der Code) – für Farben ein Dock ohne Inhalt nehmen. Menüs: `DockController.start()`, dann in den sichtbaren
  `DockPanel`s für `IconView`, `SeparatorView`, `DockHandleView` und die Fläche das nächste `menu` die Superviews
  hinauf suchen und die Titel ausgeben – gesperrt und nach `controller.toggleLock(nil)` entsperrt.
