# Nimble – Roadmap (bis 0.43 „Dost“)

Stand: 27.11.2026 · Ausgangsversion: v0.23
Reihenfolge = Arbeitsreihenfolge. Erledigtes wird abgehakt und mit der Version versehen, in der es ausgeliefert wurde.

## Phase 0 – Grundlage

- [x] Quellcode aus GitHub in den Projektordner holen, Build-Weg prüfen (lokal `swift build`, Auslieferung über GitHub Actions bei Push auf `main`)
- [x] Projekt-CLAUDE.md ergänzt: Farbpalette und Abweichungen von den Vibecoding-Regeln (v0.24)

## Phase 1 – Sicherheit

- [x] **Terminal aus der Systemkonsole entfernen** (v0.24). Die Anzeige bleibt (Systemprotokoll, Prozesse/CPU-Last, Netzwerkverbindungen), Eingabefeld und Terminal-Knopf sind weg.
- [x] **Updates nur mit gleicher Signatur installieren** (v0.24). Vorher reichte die passende Bundle-ID. Jetzt wird die Signatur gegen das Dost-Zertifikat geprüft, vor und nach dem Kopieren.
- [x] **Dateirechte härten** (v0.24). Ordner `Dost` und `clips` stehen auf 700. Hinweis: `~/Library` war schon vorher nur für das eigene Konto lesbar, das Risiko war also gering.
- [x] **Ausnahmeliste für die Zwischenablage mit Oberfläche** (v0.24). Neue Einstellung „Nie aufzeichnen“ im Reiter Zwischenablage.
- [x] **Standard-Textbaustein ohne festen Namen** (v0.24, gilt für Neuinstallationen). Statt „Florian“ steht dort der Name aus dem Benutzerkonto des Macs.
- [x] **Signatur-Zertifikat sichern.** `.p12` aus dem GitHub-Secret zurückgeholt, Fingerabdruck und Passwort geprüft, liegt im Passwortmanager. Lokale Kopie gelöscht.

## Phase 2 – Installation

- [x] **Hängen beim ersten Start untersucht** (v0.24). Wahrscheinliche Ursache: Beim allerersten Start trug sich Dost sofort als Autostart-App ein, während macOS die App noch aus einem Schattenordner startete (App Translocation). Jetzt läuft zuerst der `SelfInstaller`: Er entfernt den Quarantäne-Vermerk, startet Dost aus „Programme“ neu, und Autostart wird nur noch aus „Programme“ und im Hintergrund eingetragen. ⚠️ Noch nicht am echten Erststart getestet.
- [x] **Freischaltung ohne Terminal als Hauptweg** (v0.24). DMG-Bild, Hilfe, README und Release-Text erklären „Dennoch öffnen“, den Terminal-Befehl nur noch als Notfallweg (kopierbar in der Hilfe).
- [x] **DMG-Hintergrund in Retina-Auflösung.** War schon in Ordnung (640 und 1280 px in der TIFF), meine erste Messung hatte nur die erste Ebene gelesen. Bild neu erzeugt, `hintergrund.py` läuft jetzt auch auf dem Mac.
- [x] **ZIP-Verpackung.** Die CI baut nur die DMG. Die ZIP um die DMG ist nur nötig, wenn ein Mailprogramm `.dmg` blockiert.
- [x] ~~Apple-Entwickler-ID (99 €/Jahr)~~ – verworfen, zu teuer für ein privates Werkzeug.

## Phase 3 – Update

- [x] **Texte im Update-Dialog aktualisiert** (v0.24). Kein „Dost_v0.7.dmg“, kein „build.sh“ mehr.
- [x] **Update erkennen** (v0.24). Startet man eine neuere Dost aus einer DMG, bietet sie an, die installierte zu ersetzen (beendet die alte, prüft die Signatur, startet neu). Hauptweg bleibt „Update installieren …“, weil macOS bei einer frisch geladenen DMG erneut „Dennoch öffnen“ verlangen kann.
- [ ] **Automatische Update-Suche über GitHub** (Idee vom 29.11.2026, noch nicht entschieden)
  - Einstellung „Automatisch nach Updates suchen“, **standardmäßig aus**, dazu „Jetzt suchen“. Höchstens einmal am Tag prüfen; bei neuer Version oben im Dost-Menü „Update auf 0.xx verfügbar …“ mit Release-Notizen. Ein Klick lädt die DMG, prüft die Signatur („Dost Signatur“, vorhandener `Updater`) und ersetzt die App. Ohne Internet passiert nichts.
  - Hürde: `florianstangl/dost` ist privat, die App kann dessen Releases ohne Zugangsschlüssel nicht lesen. Kein Schlüssel in die App (wäre auslesbar).
  - Wege: (1) eigenes öffentliches Repo nur mit signierten DMGs, z. B. `dost-updates`, Veröffentlichung per `gh` beim Release – empfohlen; (2) `dost` öffentlich machen; (3) beim Knopf „Update installieren …“ bleiben.
  - Grundregel „offline, keine externen Server“: nur als ausdrücklich einschaltbare Ausnahme, in der Projekt-CLAUDE.md festhalten. Gesendet wird nur eine anonyme Anfrage an GitHub (IP sichtbar).
  - Voraussetzung: aktueller Stand muss als Release veröffentlicht sein (letztes Release ist v0.23).

## Phase 4 – Menüführung und Design

- [x] **Menüleisten-Menü nach Modulen gegliedert** (v0.24): Abschnitte Docks, Zwischenablage, Systemwerte, Bewegung, Kürzel rechts wie in macOS. Autostart nur noch in den Einstellungen.
- [x] **Begriffe vereinheitlicht** (v0.24): Systemkachel und Bewegungskachel, Hinweis-Punkte, Dock-Arten.
- [x] **Dock-Design vereinfacht** (v0.24): ein Schalter „Eigenes Design für dieses Dock“, das gemeinsame Design liegt unter „Alle Docks“.
- [x] **Design-Stile** (v0.24): Glas, Milchglas, Dunkel, Farbe, Ohne. Die Einzelregler liegen unter „Feinjustieren“.

## Neu (Wünsche vom 27.11.2026)

- [x] **Per Kürzel eingeblendete Docks verschwinden bei einem Klick daneben** (v0.24), auch nach dem Start einer App daraus. Über Menü oder „Immer sichtbar“ eingeblendete Docks bleiben stehen.
- [x] **Einstellungen grundlegend überarbeitet** (v0.24). Eine Wahl „Art des Docks“ (Leiste, Klappleiste, Klappkreis, Leiste oder Kreis an der Maus). Darunter erscheinen nur passende Optionen, z. B. beim Kreis keine Richtung, bei der Leiste kein Radius. Seite „Alle Docks“ für das gemeinsame Design, das Kürzel für alle und die Hinweis-Punkte.

- [x] **„macOS-Dock aufteilen“ als Einstieg** (v0.24). Der erste Start legt keine Docks an. Im Willkommensfenster (und unter Allgemein) gibt es die Karte „Deine Docks“:
  - **„macOS-Dock aufteilen“** spiegelt die Apps aus dem macOS-Dock in Docks nach Themen, jedes in einer anderen Dock-Art. Das macOS-Dock bleibt unverändert.
  - **„Docks anpassen …“** öffnet die Dock-Einstellungen.
  - **„Zurücksetzen“** entfernt genau die aufgeteilten Docks wieder.
  - **„Selbst ein Dock anlegen“** für alle, die von Hand anfangen wollen.
- [x] **Einstellungen sichern und laden** (v0.24). Unter Allgemein → „Sichern & Übertragen“ landen Docks mit Position und Design, Kürzel, Module und Textbausteine in einer JSON-Datei. Laden geht auch mit einer alten `docks.json`.
- [x] **„Alles zurücksetzen …“** (v0.24) unter Allgemein: entfernt alle Docks, Design, Kürzel und Module gehen auf Anfang. Textbausteine, Verlauf und Statistik bleiben.
- [x] **Fehler behoben:** Bei ausgeschaltetem Modul Zwischenablage hätte das Beenden die Textbausteine mit einer leeren Liste überschrieben.

## Feinschliff Docks (Wünsche vom 27.11.2026, nach dem Video)

- [x] **Klappleiste am Knopf erkennbar** (v0.25): eckiger Knopf, der Klappkreis bleibt rund.
- [x] **⌘ zum Verschieben** (v0.25): Mit gedrückter ⌘-Taste klappt kein Dock auf, ⌘ + Ziehen verschiebt jedes Dock – auch einen Klappkreis.
- [x] **Klappkreis am Rand** (v0.25): als Halbkreis zur freien Seite, in der Ecke als Viertelkreis. Der Knopf bleibt an seinem Platz, die Reihenfolge liest sich von oben nach unten bzw. links nach rechts.
- [x] **Mehrere Kreise nebeneinander** (v0.25): Immer nur ein Dock offen, das offene liegt oben. Nachbarn unter dem offenen Fächer klappen nicht mit auf.
- [x] **Stapel am Rand** (v0.25): Beim Aufklappen sprang der Stapel erst zur Seite (Animation startete an der Fensterkante). Außerdem lag die oberste Karte innen, sodass sich die Karten beim Auf- und Zuklappen kreuzten. Jetzt liegt sie außen am Rand, die anderen gleiten darunter hervor.
- [x] **Halbkreis kleiner** (v0.26): Die eigene Kreisgröße gilt auch für Halb- und Viertelkreise am Rand (ab 30 pt). Bei sehr kleinem Radius rücken die Symbole zusammen, sie überlappen sich höchstens um ein Viertel.
- [x] **Stapel ohne Hintergrund verschieben** (v0.26): ⌘ + Ziehen am Symbol riss nach dem ersten Ruck ab. Jetzt zieht macOS das Fenster selbst, wie beim Ziehen an der Platte.
- [x] **Hover in der Leiste** (v0.27): Das Symbol unter der Maus wird etwas größer und hebt sich zur freien Seite ab, wie im Kreis (nur kleiner, damit es im Rand der Leiste bleibt). Gilt nicht mit Magnet-Effekt.
- [x] **Einklappbare Docks einstellen** (v0.27): Solange ein Dock in den Einstellungen gewählt ist, bleibt es aufgeklappt – auch unter „Alle Docks“. Schließt man das Fenster oder wechselt den Reiter, klappt es wieder ein.
- [ ] **Idee: Einstellungen direkt am Dock** (kleines Fenster neben dem Dock statt Einstellungsfenster) – erst prüfen, ob „offen halten beim Einstellen“ schon reicht.
- [x] **Kürzel springt zu einer App** (v0.29): Tastenkombination setzt den Mauszeiger mitten auf das Fenster einer App (auch auf dem zweiten Bildschirm) und holt sie nach vorn, ohne ihr Fenster zu verschieben. Läuft sie nicht, wird sie gestartet. Verwaltet in der Spalte „Kürzel“ der Zwischenablage.
- [ ] **Idee: Klopfen aufs Gehäuse** – der Mac hat einen Beschleunigungssensor („accel“), aber keine offizielle Schnittstelle. Machbarkeitstest (lesbar ohne Admin-Rechte? Klopfen erkennbar?) steht noch aus.

## Zwischenablage: Pinnwand im Fenster (Wünsche vom 27.11.2026)

- [x] **Textbausteine im Fenster anlegen und bearbeiten** (v0.28): ＋ bzw. ⌘N legt an, Stift bzw. ⌘E bearbeitet (Titel, #Kürzel, Text, Seite). Der Editor ersetzt Mitte und rechts, esc schließt. Doppelte Kürzel werden angezeigt.
- [x] **Pinnwand mit Seiten** (v0.28): 5 Seiten (Einstellung: 5 oder 10), je 10 Plätze ⌘1 … ⌘0, Einträge rücken innerhalb der Seite nach. Seite wählen per Reiter, Ziffernblock oder ⌥1 … ⌥9. Seiten bekommen Namen (Doppelklick auf den Titel).
- [x] **Sortieren** (v0.28): Eintrag mit der Maus an einen anderen Platz ziehen (die Nummer wandert mit), auf einen Reiter ziehen legt ihn auf diese Seite. Per Tastatur ⌥↑ / ⌥↓.
- [x] **Kleines X** (v0.28): entfernt Bilder und Texte aus dem Verlauf, auf der Pinnwand nimmt es den Eintrag ab (er bleibt im Verlauf).
- [x] **Spaltenbreiten** (v0.28): Trennlinien zwischen den Spalten lassen sich ziehen, die Breiten bleiben gespeichert.
- [x] **Einstellungen entschlackt** (v0.28): Dort stehen nur noch Kürzel, Einfügen, Verlauf, Seitenzahl und ausgeschlossene Apps.

- [x] **Fenster vergrößern** (v0.29): Griff unten rechts (und Fensterränder), Größe bleibt gespeichert.
- [x] **Bildvorschau** (v0.29): Rechtsklick auf ein Bild → „Vorschau“ (groß im Fenster) oder „In ‚Vorschau‘ öffnen“; Leertaste in der Spalte Bilder.
- [x] **⌘V im Editor** (v0.29): Einfügen, Kopieren, Ausschneiden, Alles auswählen und Widerrufen funktionieren in den Feldern des Fensters.
- [x] **Spalte „Kürzel“** (v0.29): ganz rechts – App-Sprünge (anlegen, Kürzel aufnehmen, entfernen), #Kürzel der Textbausteine, feste Kürzel von Dost. Doppelt vergebene Kombinationen werden abgelehnt.
- [x] **Kachel „Kürzel“** (v0.29): dieselbe Spalte als schmale, verschiebbare Kachel am Bildschirmrand (Knopf in der Spalte oder Einstellungen). Klick auf eine App springt hin.

- [x] **Maustasten in Kürzeln** (v0.30): ⌃, ⌥, ⇧ oder ⌘ plus eine Zusatztaste der Maus (Mausrad-Klick, Zurück, Vor, weitere) – für App-Sprünge, Docks und die Zwischenablage. Der Klick wird dabei verschluckt (kein „Zurück“ im Browser). Braucht „Bedienungshilfen“.

- [x] **Docks und das macOS-Dock** (v0.32): Kein Fehler – ein dauerhaft eingeblendetes macOS-Dock reserviert seinen Bereich, Dost-Docks bleiben draußen (wie vorher). Die Änderung aus v0.31 (Docks über das macOS-Dock) ist zurückgenommen, in den Einstellungen steht ein Hinweis.

## Fokus (Wunsch vom 28.11.2026)

- [x] **Schnickschnack raus** (v0.33): Systemkachel, Systemkonsole und Bewegungszähler entfernt. Dost konzentriert sich auf Docks, Zwischenablage und die Systemwerte in der Menüleiste (inkl. freiem Festplattenspeicher). Die entfernten Teile leben als eigene App „Puls“ im Ordner `Vibe-Coding/Puls` weiter (eigene CLAUDE.md und ANLEITUNG.md, übernimmt die Bewegungs-Statistik).
- [x] **Schriftgröße der Zwischenablage einstellbar** (v0.34): Regler 80–160 % im Reiter Zwischenablage. Gilt für alle Texte im Fenster, das Suchfeld und die Kachel „Kürzel“ (die Kachel wird entsprechend breiter).
- [x] **Ablage für Dateien** (v0.35): Dateien ziehen und dabei die Maus schütteln öffnet eine Ablage (unter dem Menüleistensymbol oder an der Maus). Dateien dort parken und später an ihr Ziel ziehen. Nur Verweise, nichts wird kopiert. Einstellungen: Position, nach dem Ablegen entfernen/schließen, beim Schließen leeren. ⚠️ Schütteln über fremde Apps noch nicht am echten Mac getestet. Offen: Finder-Auswahl per Kürzel in die Ablage, Ablage am Bildschirmrand.
- [x] **Ablage: einzelne Datei entfernbar** (v0.36): Der Stapel oben hat ein ×, bei einer Datei nimmt es genau diese heraus, sonst alle.
- [x] **Links im Dock** (v0.36): „Link hinzufügen …“ in den Dock-Einstellungen und im Kontextmenü des Docks, auch per Ziehen aus der Adresszeile des Browsers. Symbol frei wählbar: SF Symbol mit Farbe oder eigenes Bild (liegt in `icons/`). Hinweis: Eigene Bilder sind nicht in „Einstellungen sichern“ enthalten.
- [x] **Dock-Kontextmenü aufgeräumt** (v0.37): „Nach vorne“ und „Nach hinten“ entfernt, Sortieren geht per Ziehen.
- [x] **Aktionen in der Ablage** (v0.37): Rechtsklick oder ⋯ – Vorschau (eigenes Fenster), Teilen, im Finder zeigen, Pfad kopieren, ZIP packen/entpacken, Bilder umwandeln (JPEG/PNG/HEIC), verkleinern (1280/1920/2560 px), Ortsdaten und Kamera-Infos entfernen, Bilder/PDFs zu einem PDF zusammenfügen. Ergebnisse ersetzen die Dateien in der Ablage und liegen in `~/Library/Caches/de.florian.dost/Ablage` (wird beim Start geleert), Originale bleiben unverändert. Offen: Videos verkleinern/als MP4.
- [x] **Zwischenablage: Text-Aktionen** (v0.38): Rechtsklick auf einen Text → „Text umwandeln“ (Zeilenumbrüche entfernen, Leerzeichen bereinigen, Groß-/Kleinschreibung, Satzanfang groß, Tracking aus Links entfernen). Ergebnis kommt oben in den Verlauf und in die Zwischenablage.
- [x] **Text aus Bild kopieren** (v0.38): offline per Vision (Deutsch/Englisch), im Fenster der Zwischenablage, in der Ablage und im Bildeditor.
- [x] **Bildbearbeitung** (v0.38): Rechteck, Ellipse, Linie, Pfeil, Textmarker, Verpixeln, Text, Rahmen mit Hintergrund, Farbe/Stärke, Rückgängig, Text erkennen, Anheften, Teilen, Sichern; „OK“ legt das Bild in die Zwischenablage. Offen: Markierungen nachträglich verschieben, Zuschneiden, Übersetzen.
- [x] **Bildschirmfoto mit Dost** (v0.38): Kürzel (Standard ⌘⇧2) → Bereich wählen → Bearbeiten → Zwischenablage. Braucht die Freigabe „Bildschirmaufnahme“. ⚠️ Am echten Mac noch nicht getestet.
- [x] **Bildschirmfotos von macOS parken** (v0.38): neue Bildschirmfotos (Merkmal `kMDItemIsScreenCapture`) landen automatisch unter „Bilder“. Bilder aus der Zwischenablage lassen sich in die Ablage legen.
- [x] **Zwischenablage-Fenster** (v0.38): kleines Zahnrad unten rechts öffnet die Einstellungen; Klick in eine andere App schließt das Fenster.
- [x] **Ordner im Dock als Ablageziel** (v0.38): Dateien auf ein Ordnersymbol ziehen → verschieben (gleiches Laufwerk) bzw. kopieren (⌥ oder anderes Laufwerk).
- [x] **Korrekturen nach dem ersten Test** (v0.39): Ablage → Ordner im Dock klappt jetzt auch (vorher ließ die Ablage nur Ziehen in andere Apps zu); „Teilen“ in der Ablage und im Editor listet die Dienste selbst auf; Strichstärke richtet sich nach der Anzeige und hat eigene Knöpfe (1/2/3); Rahmen mit wählbarem Hintergrund (Verläufe, Grau, Weiß, Dunkel, eigene Farbe) und Abstand; Anheften setzt das Bild als schwebendes Fenster an seine Stelle und schließt den Editor, mit sichtbarem ×.
- [x] **Docks sperren** (v0.39): Menüleiste, Rechtsklick oder Einstellungen. Gesperrt lässt sich nichts verschieben, herausziehen, entfernen oder hinzufügen; Ziehen an einem Symbol bewegt das Dock; Ordnersymbole nehmen weiter Dateien auf.
- [x] **Anleitung** (v0.39): eigener Reiter in den Einstellungen mit Kapiteln; „Anleitung …“ in der Menüleiste, im Rechtsklick-Menü der Docks, der Zwischenablage und der Ablage sowie „?“ im Bildeditor.
- [x] **Ablage: markieren, verschieben, rückgängig** (v0.40): Klick/⌘-Klick/⇧-Klick markiert, markierte Dateien zieht man gemeinsam, Rechtsklick gilt für die Auswahl (mehrere → ein ZIP). Herausziehen in Ordner (Finder, Schreibtisch, Docks) verschiebt standardmäßig (⌥ kopiert), umstellbar auf Kopieren oder „Wie im Finder“; andere Apps bekommen die Datei wie gewohnt. ↶ oben nimmt Packen/Umwandeln/Bearbeiten zurück (mehrere Schritte). „Teilen“ und ⋯ aus der Ablage entfernt, alles über Rechtsklick. ⚠️ Verschieben in den Finder am echten Mac prüfen.
- [x] **⌘X im Finder** (v0.40): ⌘X schneidet markierte Dateien aus (intern ⌘C), ⌘V im Zielordner verschiebt (⌥⌘V „Objekt hierher bewegen“). Nicht beim Umbenennen/in Textfeldern. Abschaltbar, braucht „Bedienungshilfen“. ⚠️ Am echten Mac prüfen.
- [x] **App-Sprung holt Fenster zurück** (v0.41): minimierte Fenster werden wieder aufgeklappt, ohne offenes Fenster öffnet die App eins (wie ein Klick aufs Dock-Symbol, z. B. Finder nach ×). Der Finder-Schreibtisch zählt nicht als Fenster. ⚠️ Am echten Mac prüfen.
- [x] **Ablage schneller erreichbar** (v0.42): eigenes Symbol in der Menüleiste (Klick öffnet/schließt, Zahl = Dateien darin, Rechtsklick = Aktionen; abschaltbar) und Kürzel ⌃⌥A (änderbar). Das Menü von Dost zeigt das Kürzel, „Jetzt öffnen“ in den Einstellungen bleibt.
- [x] **Ablage-Anzeige als Punkt** (v0.43): Standard ist jetzt ein kleiner oranger Punkt am Dost-Symbol, solange Dateien in der Ablage liegen. Wahlweise eigenes Ablage-Symbol oder keine Anzeige.

## Nächste Schritte

- [ ] Neuinstallation auf dem eigenen Mac testen: Freischaltung, Hängen behoben?, Willkommensfenster, „macOS-Dock aufteilen“, Docks selbst neu anlegen
- [ ] Danach: Feinschliff an Design und Funktionen

## Nimble 1.10

- [x] **Video-Editor mit Zeitleiste** (v1.10): Lineal, Bildspur mit Vorschaubildern, je Tonquelle eine Spur mit Wellenform. S schneidet an der roten Linie, Teil anklicken + ⌫ löscht (statt Bereich markieren), ⌘Z/⇧⌘Z, ←/→ bildgenau, ↑/↓ von Schnitt zu Schnitt, Zoom per Regler/⌘+/zwei Finger, Rechtsklick-Menü.
- [x] **Ton getrennt bearbeiten** (v1.10): „Ton verbunden/getrennt“; getrennt gelten Schnitt und ⌫ nur für die angeklickte Tonspur – dort still, das Bild läuft weiter. „Ton zurückholen“.
- [x] **Mikrofon-Welle während der Aufnahme** (v1.10): Pegel-Messung versteht jetzt alle PCM-Formate (vorher nur Float32 → Linie blieb flach).
- [x] **Aufnahmebereich ohne Hand** (v1.10): normaler Pfeil (Hand flackerte), ✥ dauerhaft in der Mitte, Griffe bleiben.
- [x] **Glas-Look** (v1.10): Steuer- und Auswahl-Leiste mit `glassEffect` ab macOS 26, Editor dunkel mit Glas-Knöpfen.
- [ ] Mit echtem Mikrofon prüfen, dass die Welle während der Aufnahme ausschlägt (Format des Mikrofons im echten Betrieb ist nicht gemessen).
- [ ] Editor mit einer echten, langen Aufnahme (10+ Minuten) ausprobieren: Zoom, Wellenform, Tempo beim Schneiden.
- [ ] Ideen: Teile verschieben/umordnen, Ton leiser statt still für einen Teil (Ducking), Ein-/Ausblenden, Standbild exportieren.

## Nimble 1.9

- [x] **Dock schnell nach hinten/vorn** (v1.9): Rechtsklick auf Symbol oder Dock zeigt je nach Lage „Dock in den Hintergrund“ bzw. „Dock in den Vordergrund“ (ersetzt den Haken „Über allen Fenstern“, der nur auf der freien Fläche stand). Nimble-Menü: „Alle Docks in den Hintergrund/Vordergrund“ für alle festen Docks – auch um verdeckte Docks zurückzuholen. Pop-up-Docks bleiben immer vorn.
- [x] **Anordnung je Bildschirm-Aufbau** (v1.9): `AppConfig.screenLayouts` (Schlüssel aus Hersteller/Modell/Seriennummer, eingebaut = „builtin“). Gemerkt werden Lage, Sichtbarkeit und Ebene fester Docks; beim An-/Abstecken wird geladen, ein neuer Aufbau übernimmt anteilig die Stellen des alten (vom fehlenden Bildschirm geholt → hinter die Fenster). Von Hand: Nimble-Menü → „Bildschirm-Profil“, Einstellungen → Alle Docks → Bildschirme (übernehmen, vergessen).
- [x] **Docks standardmäßig gesperrt** (v1.9): Ziehen verschiebt das Dock; „Symbole anordnen“ entsperrt kurz (Symbole wackeln, nach 45 s ohne Maus an den Docks wieder gesperrt). Hinzufügen geht auch gesperrt. Bestehende Einstellungen einmalig auf gesperrt (Version 4).
- [x] **Einstellungen aufgefrischt** (v1.9): Dock-Vorschau, Dock-Arten als Kacheln, weiche Übergänge (nicht bei „Bewegung reduzieren“), kurze Hinweise mit „?“ für Details, Hinweise linksbündig, Regler ohne Striche, Mikrofon als eine Auswahl, Ebene als „Vor/Hinter den Fenstern“.
- [x] **Aufnahmebereich verschieben sichtbar** (v1.9): Zeiger wird über `mouseMoved` gesetzt (Zeiger-Bereiche gelten nur im aktiven Fenster), ✥ in der Mitte, esc beim Ziehen setzt zurück.
- [x] **Sicherheit** (v1.9): `SECURITY.md`, Abschnitt in der README, vertrauliche Meldungen auf GitHub eingeschaltet, Prüfsumme und VirusTotal-Link in den Release-Notizen (`virustotal.sh`, Schlüssel im Schlüsselbund „Nimble VirusTotal“ bzw. Secret `VIRUSTOTAL_API_KEY`).
- [ ] Bildschirm-Profile mit echtem Abstecken prüfen (Laptop allein → wieder angesteckt).
- [ ] Optional: Apple-Entwicklerkonto + Notarisierung (99 €/Jahr) – würde „Dennoch öffnen“ überflüssig machen.

## Nimble 1.8

- [x] **Bereich vor der Aufnahme anpassen** (v1.8): Griffe an Ecken und Kantenmitten, passende Pfeil-Zeiger; innen greifen verschiebt. Mauszeiger-Bereiche überlappen sich nicht mehr (vorher evtl. Fadenkreuz statt Hand).
- [x] **Mikrofon vorher wählen und hören** (v1.8): Menü in der Auswahl-Leiste (Ohne / Standard / jedes Gerät), Welle zeigt live den Pegel; nicht freigegeben → Hinweis. Mithören endet, bevor die Aufnahme startet.
- [x] **Tonwelle in der Steuerleiste** (v1.8): 18 Balken, zehnmal pro Sekunde, grau bei Pause.
- [x] **Videos im Zwischenablage-Verlauf** (v1.8): gesicherte Aufnahmen und exportierte Videos in der Spalte „Bilder & Videos“ mit Vorschaubild und Länge; einfügen = Datei, herausziehen, abspielen, im Finder zeigen, bearbeiten. Nicht anheftbar; Entfernen löscht nie das Video.
- [x] **Zwischenablage per Doppeltipp** (v1.8): ersetzt „STRG antippen“, das bei STRG-Kombinationen fälschlich auslöste. Wählbar Strg, ⌥, ⇧ (Standard Strg; je Tipp höchstens 0,25 s gedrückt, Abstand unter 0,4 s, jede Taste dazwischen bricht ab – ⌘ und fn nicht, die nutzt macOS fürs Diktieren) oder X, Q, Y, J, V, K (zweimal innerhalb 0,3 s, keine andere Taste, kein Klick, nicht gehalten; im Textfeld laut Bedienungshilfen werden die beiden Buchstaben per ⌫ gelöscht, sonst nicht) oder aus. Wer STRG antippen an hatte, bekommt Strg doppelt.
- [ ] Mit echtem Mikrofon prüfen: Welle in der Auswahl-Leiste, danach Aufnahme mit Ton.
- [ ] Doppeltipp in echten Apps prüfen: Strg doppelt, schnelle Strg-Kombinationen (dürfen nicht öffnen), Buchstaben in Notizen/Browser, Mail mit ausgewählter Nachricht (nichts löschen).

## Nimble 1.7

- [x] **Markierung in der Zeitleiste verschieben** (v1.7): in die Markierung greifen und ziehen (Länge bleibt, endet am Videoanfang/-ende); Klick ohne Ziehen springt nur. Zeiger zeigt Hand bzw. Pfeile an den Rändern.
- [x] **Auswahl-Leiste außerhalb der Markierung** (v1.7): rückt über/unter den markierten Bereich; passt nichts (ganzer Bildschirm), bekommt sie einen dunklen Rand. Mit der Maus verschiebbar. Hand-Zeiger über einem markierten Bereich.
- [x] **Steuerleiste verschiebbar, Zeit überlappt nicht mehr** (v1.7): Leiste wächst mit dem Inhalt („Pause 1:02:03“), Greiffläche hinter Punkt und Zeit.
- [x] Fenster-Aufnahme folgt dem Fenster – war schon so, mit echtem Test (Fenster verschoben während der Aufnahme) bestätigt.

## Nimble 1.6

- [x] **Apps aus dem Dock beenden** (v1.6): Rechtsklick → Ausblenden/Beenden, ⌥ Sofort beenden, sonst Öffnen – wie im macOS-Dock.
- [x] **Klick-Rückmeldung und startende Apps** (v1.6): kurzes Aufflackern bei jedem Klick; Symbol atmet ruhig, bis die App fertig gestartet ist (erst ab 0,4 s, höchstens 30 s).
- [x] **Absturz beim Start der Bildschirmaufnahme behoben** (v1.6).

## Nimble 1.5

- [x] **Modul Bildschirmaufnahme** (v1.5): Bereich/Fenster/Bildschirm, Mikrofon + Systemton (gemischt und getrennt), leuchtender Rahmen, Steuerleiste mit Pegeln, Pause, Höchstdauer, Wachhalten, Absturzschutz, Zeiger-Punkt und Klick-Wellen, Schneiden und Lautstärke je Quelle; nach der Aufnahme Fenster mit Export (MP4/MOV mit Auflösung und Qualität, nur Ton M4A/WAV), Höchstdauer frei in Minuten.

### Ideen für später

- [ ] Webcam-Bild in einer Ecke (rund, verschiebbar)
- [ ] Zeigerstil nachträglich im Editor ändern (dafür Zeiger getrennt aufnehmen)
- [ ] Bereich nach dem Aufziehen an den Rändern in der Größe ändern
- [ ] Automatisches Heranzoomen bei Klicks
- [ ] MP3-Export (braucht einen eigenen Encoder, macOS bringt keinen mit)
- [ ] Reine Tonaufnahme ohne Bild (kleinere Zwischendatei)
- [ ] Ton im Editor getrennt vom Bild bearbeiten (z. B. Ton an einer Stelle schneiden oder stumm schalten, Bild behalten)

## Nimble 1.4

- [x] **Lüfter in den Systemwerten** (v1.4): Drehzahl über den Systemcontroller (`Fans.swift`, nur lesend), Menüleiste „FAN“ als Balken in Prozent (Lage zwischen kleinster und größter Drehzahl), Menü mit Umdrehungen, ohne Lüfter ausgeblendet.

## Nimble 1.3

- [x] **Ablage → andere Apps** (v1.3): nach außen immer `.copy` anbieten; macOS legt die erlaubten Arten fest, sobald der Zeiger Nimble verlässt, darum springt die Datei in ChatGPT/Claude nicht mehr zurück. Finder verschiebt weiter.

## Nimble 1.2

- [x] **Aufteilen rechnet mit der echten Leistengröße** (v1.2): eine Quelle `DockController.barSize`, auch mit eingeblendetem Dock-Namen; rechte Leisten 8 pt vom Rand.
- [x] **Vorhandene Docks bleiben frei** (v1.2): neue Leisten werden nicht mehr über eigene Docks gelegt.
- [x] **Volles macOS-Dock: zweite Reihe statt kleiner Symbole** (v1.2): alle Docks behalten das gemeinsame Design.
- [x] **Bildschirm unter der Maus** (v1.2): bei mehreren Monitoren erscheinen die Leisten dort, wo man gerade arbeitet.
- [x] **Prüfrezept** `.claude/skills/verify`: echte Dock-Fenster, leere Testdaten, echter Klick in der Einrichtung.

## Nimble 1.1

- [x] **Einrichtung: sichtbare Leisten statt gemischter Dock-Arten** (v1.1). „macOS-Dock aufteilen“ verteilt jedes Thema als Leiste auf die Bildschirmränder, ohne Überlappung; zu volle Docks bekommen kleinere Symbole.
- [x] **Docks nach der Einrichtung gesperrt** (v1.1), mit Hinweis zum Entsperren über die Menüleiste.

## Nimble 1.0

- [x] **Öffentliches Repo `florianstangl/nimble` mit MIT-Lizenz** (v1.0). README neu, Release-Text ohne „nur privat“.
- [x] **Automatische Updates über GitHub** (v1.0). Einmal am Tag Abfrage des neuesten Releases, Download, Signaturprüfung, Neustart. Abschaltbar in Allgemein → Updates und in der Einrichtung.

- [x] **Neuer Name „Nimble – Dock your stuff“** (v1.0) mit neuem Zeichen (drei aufsteigende Punkte, einfarbig), neue Bundle-ID und neues Zertifikat „Nimble Signatur“.
- [x] **Übernahme aus Dost** (v1.0): Docks, Zwischenablage, Pins, Bilder und Fenstergrößen; laufendes Dost wird vorher beendet, alte App auf Wunsch in den Papierkorb.
- [x] **„Was ist neu“** (v1.0): Klick auf die Versionsnummer unten in den Einstellungen. Quelle ist `Changelog.json`, daraus entstehen auch die Release-Notizen.
- [x] **Fester Direkt-Link** (v1.0): `…/releases/latest/download/Nimble.dmg` für die Webseite.
- [x] **Veröffentlicht als Release v1.0** am 30.11.2026.
- [x] **Pins exportieren/importieren** (v1.0): nur die Pinnwand, mit Bildern; Hinzufügen oder Ersetzen.
- [x] **Einrichtung beim ersten Start** (v1.0) nach dem Vorbild von Vorssaint: Module, wichtigste Einstellungen, Berechtigungen mit Live-Prüfung, überspringbar.
- [x] **Einstellungen aufgeräumt** (v1.0): Zwischenablage als übersichtliche Abschnitte, eigener Reiter „Ablage“, Dock-Optionen nur dort, wo sie wirken (Ebene bei Docks an der Maus, Namen im Kreis, Ecken/Abstand im Kreis, Knopffarbe, Trennstriche im Kreis, „Klappt auf nach“).
- [x] ~~GitHub-Repo umbenennen~~ – stattdessen neues öffentliches Repo `florianstangl/nimble` (v1.0).
