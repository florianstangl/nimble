# Dost – Roadmap

Stand: 27.11.2026 · Ausgangsversion: v0.23
Reihenfolge = Arbeitsreihenfolge. Erledigtes wird abgehakt und mit der Version versehen, in der es ausgeliefert wurde.

## Phase 0 – Grundlage

- [x] Quellcode aus GitHub in den Projektordner holen, Build-Weg prüfen (lokal `swift build`, Auslieferung über GitHub Actions bei Push auf `main`)
- [x] Projekt-CLAUDE.md vorhanden (im Repo). Offen: Farbpalette und Abweichungen von den Vibecoding-Regeln (native App statt Single-File-HTML) ergänzen

## Phase 1 – Sicherheit

- [x] **Terminal aus der Systemkonsole entfernen** (v0.24). Die Anzeige bleibt (Systemprotokoll, Prozesse/CPU-Last, Netzwerkverbindungen), Eingabefeld und Terminal-Knopf sind weg.
- [x] **Updates nur mit gleicher Signatur installieren** (v0.24). Der Updater prüft bisher nur die Bundle-ID, entfernt dann die Quarantäne und startet die neue App. Künftig wird die Code-Signatur der neuen App gegen das Dost-Zertifikat geprüft, bevor etwas ersetzt wird.
- [x] **Dateirechte härten** (v0.24). Ordner `Dost` und `clips` stehen auf 700. Hinweis: `~/Library` war schon vorher nur für das eigene Konto lesbar, das Risiko war also gering.
- [x] **Ausnahmeliste für die Zwischenablage mit Oberfläche** (v0.24). `excludedApps` gibt es schon in der Konfiguration, aber ohne Schalter. Einstellung „Diese Apps nie aufzeichnen“ ergänzen.
- [x] **Standard-Textbaustein ohne festen Namen** (v0.24, gilt für Neuinstallationen). „Viele Grüße / Florian“ durch den Namen aus dem Benutzerkonto des Macs ersetzen.
- [ ] **Signatur-Zertifikat sichern.** „Dost Signatur“ liegt nur als GitHub-Secret vor (nicht im Schlüsselbund, keine `.p12` auf dem Mac gefunden), und Secrets lassen sich nicht zurücklesen. Die `.p12` samt Passwort sicher ablegen (z. B. Passwortmanager). Ein neues Zertifikat würde bei allen die Freigabe „Bedienungshilfen“ zurücksetzen und den Updater blockieren, bis der Hash angepasst ist.

## Phase 2 – Installation

- [ ] **Hängen beim ersten Start untersuchen.** Prüfen, was Dost beim Start anstößt, solange die App noch unter Quarantäne steht (Autostart-Eintrag, Berechtigungsabfrage, App Translocation).
- [ ] **Freischaltung ohne Terminal als Hauptweg.** Achtung: In v0.18 wurde bewusst auf den Terminal-Weg umgestellt, vorher erst den Grund klären. „Systemeinstellungen → Datenschutz & Sicherheit → Dennoch öffnen“ zuerst, den Terminal-Befehl nur als Notfallweg. Den Befehl kopierbar anbieten statt nur im Bild.
- [ ] **DMG-Hintergrund in Retina-Auflösung prüfen.** Eine @2x-Datei liegt im Repo und wird in der CI eingebunden. In der v0.23-DMG war trotzdem nur 640×480 erkennbar, also nachmessen.
- [ ] **ZIP-Verpackung überdenken.** Nur beibehalten, wenn Mailversand die DMG blockiert.
- [ ] *(Entscheidung Florian)* Apple-Entwickler-ID und Beglaubigung durch Apple (99 €/Jahr). Damit entfiele die Freischaltung komplett.

## Phase 3 – Update

- [ ] **Texte im Update-Dialog aktualisieren.** Kein „Dost_v0.7.dmg“ mehr, keine Begriffe wie „GitHub (Releases)“, „build.sh“ oder „Fertig“-Ordner in Meldungen für Endnutzer.
- [ ] **Update erkennen statt Datei auswählen.** Startet man eine neuere Dost aus der DMG, während die alte läuft, fragt Dost „Auf vX.Y aktualisieren?“. Optional zusätzlich: DMG aufs Menüleisten-Symbol ziehen.

## Phase 4 – Menüführung und Design

- [ ] **Menüleisten-Menü nach Modulen gruppieren**, mit Tastenkürzeln rechts daneben. Autostart und Update nach unten oder in die Einstellungen.
- [ ] **Begriffe vereinheitlichen.** Systemwerte/System, Hinweis-Punkte/rote Punkte, zwei verschiedene „Kacheln“.
- [ ] **Dock-Design vereinfachen.** Ein Schalter „Eigenes Design für dieses Dock“ (standardmäßig aus) plus Knopf „Als Standard übernehmen“ statt zwei Häkchen.
- [ ] **Design-Presets.** 3–4 fertige Stile, die Einzelregler in einen aufklappbaren Bereich „Feinjustieren“.
