import SwiftUI
import AppKit

/// Öffnet die Anleitung (Reiter in den Einstellungen), auf Wunsch gleich an einem Kapitel.
/// Den Weg dorthin setzt der AppDelegate.
@MainActor
enum Guide {
    static var handler: ((String?) -> Void)?

    static func open(_ section: String? = nil) {
        handler?(section)
    }

    /// Menüpunkt „Anleitung …“ für Rechtsklick- und Menüleisten-Menüs
    static func menuItem(_ section: String? = nil) -> NSMenuItem {
        let item = ShelfMenuItem("Anleitung …", symbol: "book") { Guide.open(section) }
        return item
    }
}

struct GuideSection: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let intro: String
    let points: [(String, String)]
}

enum GuideContent {
    static let sections: [GuideSection] = [
        GuideSection(
            id: "ueberblick", title: "Überblick", symbol: "sparkles",
            intro: "Nimble lebt in der Menüleiste (das Zeichen mit den drei aufsteigenden Punkten) und hilft beim konzentrierten Arbeiten. Alles bleibt auf deinem Mac: kein Konto, kein Tracking. Ins Netz geht nur die Update-Suche bei GitHub (abschaltbar).",
            points: [
                ("Der Name", "Nimble heißt flink, wendig, behände. So soll sich die App anfühlen: Was du brauchst, ist mit einem Griff da – und danach ist Nimble wieder aus dem Weg. Dazu passt „Dock your stuff“: Deine Sachen legen dort an, wo du arbeitest. Die drei aufsteigenden Punkte im Zeichen stehen für einen kleinen, leichten Sprung."),
                ("Module", "Docks, Zwischenablage (mit Bildschirmfotos), Ablage für Dateien, Systemwerte und Bildschirmaufnahme. Jedes Modul einzeln ein- und ausschalten unter Einstellungen → Allgemein – auch nur eines, z. B. nur die Ablage."),
                ("Menüleiste", "Klick auf das Nimble-Symbol zeigt ganz oben die Einstellungen, darunter alles für alle Docks (ein/aus, vorn/hinten, sperren, neues Dock), die Zwischenablage, die Ablage und „Bildschirmfoto aufnehmen“ – mit den Tastenkürzeln rechts daneben. Ein einzelnes Dock steuerst du per Rechtsklick auf das Dock oder mit seinem Kürzel."),
                ("Einrichtung", "Beim ersten Start führt Nimble durch Module, wichtige Einstellungen und Berechtigungen. Erneut aufrufen: Einstellungen → Allgemein → „Einrichtung erneut durchgehen …“. Einstellungen aus Dost übernimmt Nimble beim ersten Start automatisch."),
                ("Rechtsklick", "Fast überall gibt es ein Rechtsklick-Menü mit den passenden Aktionen: auf Docks (überall dasselbe Menü, auf einem Symbol oben ergänzt um Einträge für genau diese App), auf Symbole, auf Einträge der Zwischenablage und auf Dateien in der Ablage. Dort steht auch „Anleitung …“."),
                ("Hilfe in den Einstellungen", "Das Fragezeichen oben rechts in den Einstellungen öffnet die Anleitung genau zu dem Bereich, in dem du gerade bist. Das kleine ? neben einer Einstellung erklärt nur diese eine Option."),
            ]),
        GuideSection(
            id: "docks", title: "Docks", symbol: "dock.rectangle",
            intro: "Zusätzliche Docks für die Apps, Ordner, Dateien und Links, die du für eine Aufgabe brauchst.",
            points: [
                ("Neues Dock", "Menüleiste → „Neues Dock …“ oder Einstellungen → Docks → ＋. „macOS-Dock aufteilen“ (Einstellungen → Allgemein) verteilt die Apps aus dem normalen Dock auf Leisten nach Themen am Bildschirmrand. Ob ein Dock lieber als Knopf, Kreis oder an der Maus erscheint, stellst du danach pro Dock ein."),
                ("Dock-Arten", "Leiste (immer offen), Klappleiste und Klappkreis (eingeklappt als Knopf oder Stapel, öffnen beim Drüberfahren), Leiste oder Kreis an der Maus (erscheinen per Kürzel direkt am Mauszeiger). In den Einstellungen klappt jede Art-Kachel unter der Maus um und zeigt dein Dock in dieser Art. Dem Knopf gibst du eine Farbe, auf Wunsch ein Symbol und eine eigene Größe."),
                ("Inhalt", "In den Einstellungen eines Docks steht „Inhalt“ gleich oben: erst Apps wählen, dann das Dock einrichten. Oder Apps, Ordner und Dateien aus dem Finder auf das Dock ziehen. Links aus der Adresszeile des Browsers ebenso – oder Rechtsklick → Hinzufügen → „Link …“, mit frei wählbarem Symbol. Makros gehen dort auch, wenn das Modul an ist."),
                ("Sortieren", "Rechtsklick → „Symbole anordnen“: Die Symbole wackeln leicht, jetzt lassen sie sich ziehen, auch in ein anderes Dock. Aus allen Docks herausgezogen und losgelassen, verschwindet ein Symbol. Fertig mit Rechtsklick → „Fertig – Docks sperren“ – oder du lässt die Docks eine Weile in Ruhe, dann sperrt Nimble sie von selbst wieder."),
                ("Ordner", "Klick auf ein Ordnersymbol zeigt den Inhalt als Menü. Zieht man Dateien direkt auf ein Ordnersymbol, landen sie in diesem Ordner: auf demselben Laufwerk verschoben, sonst kopiert, mit ⌥ immer kopiert."),
                ("Verschieben", "Ein gesperrtes Dock einfach an einem Symbol ziehen – das ganze Dock wandert mit. Beim Anordnen mit gedrückter ⌘-Taste. Ist das macOS-Dock dauerhaft eingeblendet, hält Nimble dessen Bereich frei."),
                ("App startet", "Beim Klick flackert das Symbol kurz auf. Braucht eine App länger zum Starten, pulsiert ihr Symbol danach ruhig, bis sie bereit ist – so siehst du, dass der Klick angekommen ist. Ein weiterer Klick ist nicht nötig."),
                ("Apps beenden", "Rechtsklick auf eine laufende App (Punkt darunter) → „Ausblenden“ oder „Beenden“ – wie im macOS-Dock. Mit gedrückter ⌥-Taste wird daraus „Sofort beenden“ für hängende Apps (ungesicherte Änderungen gehen dabei verloren). Läuft die App nicht, steht dort „Öffnen“."),
                ("Vorn oder hinten", "Rechtsklick auf ein Dock oder ein Symbol → „Dock in den Hintergrund“: Es liegt dann auf dem Schreibtisch hinter deinen Fenstern – praktisch auf dem kleinen Laptop-Bildschirm. Zurück mit „Dock in den Vordergrund“. Für alle Docks auf einmal: Menüleiste → „Alle Docks in den Hintergrund“ bzw. „… in den Vordergrund“ – so holst du auch ein verdecktes Dock wieder nach vorn."),
                ("Sperren", "Docks sind von Anfang an gesperrt: Ein Klick öffnet, Ziehen verschiebt das ganze Dock, nichts verrutscht oder geht aus Versehen verloren. Neue Apps, Ordner und Links lassen sich trotzdem hinzufügen, Ordnersymbole nehmen weiter Dateien auf. Dauerhaft entsperren: Einstellungen → Docks → Alle Docks → „Docks sperren“ aus."),
                ("Laptop und Schreibtisch", "Nimble merkt sich für jeden Bildschirm-Aufbau, wo jedes Dock liegt, ob es eingeblendet ist und ob es vor oder hinter den Fenstern liegt. Steckst du den großen Bildschirm ab, holt Nimble dessen Docks an dieselbe Stelle des Laptops und legt sie hinter die Fenster; was du dann änderst, gilt nur unterwegs. Steckst du ihn wieder an, ist alles wie vorher. Eine andere Anordnung holst du über Menüleiste → „Bildschirm-Profil“ oder Einstellungen → Docks → Alle Docks → Bildschirme."),
                ("Kürzel", "Jedes Dock kann ein eigenes Tastenkürzel zum Ein- und Ausblenden bekommen, dazu eines für „Alle Docks ein/aus“."),
                ("Aussehen", "Einstellungen → Docks → „Alle Docks“ legt das gemeinsame Design fest; jedes Dock kann ein eigenes bekommen. Während ein Dock in den Einstellungen gewählt ist, bleibt es aufgeklappt."),
            ]),
        GuideSection(
            id: "zwischenablage", title: "Zwischenablage", symbol: "doc.on.clipboard",
            intro: "Alles, was du kopierst, landet im Verlauf. Das Fenster zeigt vier Spalten: Pinnwand, Texte, Bilder & Videos und Kürzel.",
            points: [
                ("Öffnen", "Mit dem Kürzel (Standard ⌃⌥V) oder indem du Strg zweimal schnell tippst. Die Taste ist wählbar (Einstellungen → Zwischenablage): Strg, ⌥, ⇧ oder ein Buchstabe wie X – getippte Buchstaben verschwinden im Textfeld wieder. Ein Klick in eine andere App schließt das Fenster wieder."),
                ("Suchen und einfügen", "Einfach lostippen sucht. ↑↓ wählt, ← → wechselt die Spalte, ↩ fügt ein, ⌘1 … ⌘0 fügt einen Platz der Pinnwand ein, esc schließt."),
                ("Im Suchfeld", "Wie in jedem Textfeld: ⌘V fügt einen Suchtext ein, ⌘C, ⌘X, ⌘A und ⌘Z gehen auch. ⌘⇧← markiert den Suchtext bis zum Anfang, ⌫ löscht ihn danach. ⌘⌫ löscht Suchtext, nie einen Eintrag."),
                ("Datum", "Im Verlauf steht über jedem Tag eine Überschrift („Heute“, „Gestern“, „Sonntag, 29. November“), an jedem Eintrag die Uhrzeit. Feste Pins zeigen keine Zeit."),
                ("Verlauf leeren", "Der Papierkorb unten rechts leert nach einer Rückfrage die Texte oder die Bilder & Videos im Verlauf. Die Pinnwand bleibt, Videodateien bleiben auf dem Mac."),
                ("Text umwandeln", "Rechtsklick auf einen Text → „Text umwandeln“: Zeilenumbrüche entfernen, Leerzeichen bereinigen, GROSS/klein, Satzanfang groß, Tracking aus Links entfernen. Das Ergebnis steht danach oben und ist kopiert."),
                ("Bilder", "Leertaste zeigt eine große Vorschau. Rechtsklick → Bearbeiten, „Text erkennen und kopieren“ (offline) oder „In die Ablage legen“."),
                ("Videos", "Gesicherte Aufnahmen und exportierte Videos erscheinen bei den Bildern. Einfügen legt die Videodatei ein (z. B. in Mail oder einen Chat), herausziehen geht auch. Rechtsklick → Abspielen, Im Finder zeigen, Bearbeiten. Entfernen nimmt nur den Eintrag weg, das Video bleibt."),
                ("Einstellungen", "Das kleine Zahnrad unten rechts im Fenster führt direkt zu den Einstellungen der Zwischenablage, z. B. Schriftgröße, Verlauf und „Nie aufzeichnen“ für Passwort-Apps."),
            ]),
        GuideSection(
            id: "pinnwand", title: "Pinnwand und Textbausteine", symbol: "pin",
            intro: "Links im Fenster liegen deine festen Einträge – auf bis zu 10 Seiten mit je 10 Plätzen.",
            points: [
                ("Seiten", "Reiter anklicken, Ziffernblock oder ⌥1 … ⌥9. Doppelklick auf einen Reiter benennt die Seite um."),
                ("Neu und bearbeiten", "＋ oder ⌘N legt einen Textbaustein an, ⌘E bearbeitet, ⌘P heftet einen Eintrag aus dem Verlauf an. ⌘⌫ (bei leerer Suche) löscht den gewählten Eintrag – erst nach Rückfrage."),
                ("Sortieren", "Einträge ziehen oder ⌥↑↓ – auch auf einen anderen Seiten-Reiter."),
                ("#Kürzel", "Gib einem Baustein ein #Kürzel (z. B. #gruss). Tippst du es in irgendeiner App, ersetzt Nimble es durch den Text. Braucht die Freigabe „Bedienungshilfen“."),
                ("Exportieren und importieren", "Einstellungen → Zwischenablage → „Pins exportieren …“ speichert alle Pins (Texte, Bilder, Titel, #Kürzel, Seiten) in einer Datei – zum Sichern oder Teilen. „Pins importieren …“ fügt sie hinzu oder ersetzt deine Pinnwand; der Verlauf ist nie enthalten. Gleiche Pins kommen nicht doppelt, vergebene #Kürzel bleiben deine."),
            ]),
        GuideSection(
            id: "kuerzel", title: "Kürzel und App-Sprünge", symbol: "keyboard",
            intro: "Die Spalte „Kürzel“ ganz rechts zeigt alle Tastenkürzel auf einen Blick.",
            points: [
                ("Zu App springen", "＋ in der Spalte „Kürzel“ → App wählen → Kürzel festlegen. Das Kürzel holt die App nach vorn und setzt den Mauszeiger auf ihr Fenster – auch auf einem zweiten Bildschirm."),
                ("Mit Maustaste", "Als Kürzel geht auch eine Zusatztaste der Maus – allein (z. B. Mausrad-Klick, um ein Dock aufzurufen) oder zusammen mit ⌃, ⌥ oder ⌘ (z. B. ⌃⌥ + Maus-Vor). Allein gehört die Taste dann überall Nimble: Ein Mausrad-Klick öffnet in Browsern keine Links mehr in neuen Tabs. Mit einer Umschalttaste dazu bleibt sie frei. Braucht die Freigabe „Bedienungshilfen“."),
                ("Mit Touchpad-Geste", "Als Kürzel geht auch eine Geste auf dem Trackpad: Kürzel-Feld anklicken, dann die Geste machen. Zur Wahl stehen mit drei Fingern nach oben, unten, links oder rechts wischen sowie mit drei oder vier Fingern tippen – allein oder mit gedrückter ⌃, ⌥, ⇧ oder ⌘ (z. B. ⌥ + 3 Finger ↑). So holt z. B. „3 Finger ↑“ ein Dock hervor und „4-Finger-Tipp“ die Zwischenablage. Braucht keine Freigabe."),
                ("Welche Gesten frei sind", "Der 4-Finger-Tipp ist immer frei, macOS nutzt ihn nie. Die Drei-Finger-Gesten nutzt macOS auf Wunsch selbst (Mission Control, Vollbild-Apps wechseln, Nachschlagen, Ziehen mit drei Fingern). Dann passiert beides – das Kürzel-Feld warnt deshalb orange. Abschalten unter Systemeinstellungen → Trackpad → „Weitere Gesten“ bzw. „Zeigen und Klicken“, das Ziehen unter Bedienungshilfen → Zeigersteuerung → Trackpad-Optionen. Gesten, die macOS fest belegt (zwei Finger, vier Finger wischen, Kneifen), bietet Nimble bewusst nicht an."),
                ("Gut zu wissen", "Nimble liest dafür nur die Fingerbewegungen auf dem Trackpad mit, solange ein Kürzel eine Geste nutzt – nichts davon wird gespeichert. Ein echter Klick mit drei Fingern zählt nicht als Tipp. Gesten gehen mit dem eingebauten Trackpad und dem Magic Trackpad, nicht mit der Magic Mouse."),
                ("Als Kachel", "Die Spalte lässt sich als schmale Kachel an den Bildschirmrand legen (Einstellungen → Zwischenablage → Kürzel)."),
            ]),
        GuideSection(
            id: "ablage", title: "Ablage für Dateien", symbol: "tray.and.arrow.down",
            intro: "Ein Zwischenparkplatz für Dateien: ablegen, in Ruhe den Ordner oder die App wechseln, dann ans Ziel ziehen.",
            points: [
                ("Öffnen", "Dateien ziehen und dabei die Maus kurz schütteln, ⌃⌥A drücken (änderbar) oder im Nimble-Menü „Ablage für Dateien“ wählen. Dasselbe schließt sie wieder. Liegen Dateien darin, leuchtet der große Punkt des Nimble-Zeichens orange; wahlweise gibt es ein eigenes Ablage-Symbol mit Anzahl (Einstellungen → Ablage). Sie erscheint unter dem Symbol oder an der Maus (einstellbar)."),
                ("Herausziehen", "Den Stapel oben ziehen = alle Dateien, eine Zeile ziehen = diese (oder alle markierten). In Ordner wird standardmäßig verschoben, mit ⌥ beim Loslassen kopiert. Umstellen: Rechtsklick in der Ablage oder Einstellungen → Ablage. Mail, Browser und andere Apps bekommen die Datei wie gewohnt."),
                ("Markieren", "Klick auf eine Zeile markiert sie, ⌘-Klick nimmt weitere dazu, ⇧-Klick einen Bereich. Markierte Dateien zieht man gemeinsam, und der Rechtsklick gilt für alle markierten – z. B. „Als ZIP packen“ macht daraus ein einziges ZIP."),
                ("Entfernen", "× am Stapel nimmt die Datei (oder alle) aus der Ablage, × an einer Zeile nur diese. Die Dateien selbst bleiben, wo sie sind."),
                ("Aktionen", "Rechtsklick auf eine Datei, die Kopfzeile oder eine freie Stelle: Vorschau, Im Finder zeigen, Pfad kopieren, als ZIP packen oder entpacken, Bild bearbeiten, Text erkennen, Bilder umwandeln (JPEG, PNG, HEIC), verkleinern, Ortsdaten entfernen, Bilder und PDFs zu einem PDF zusammenfügen. Bei Ton und Video: „Transkript erstellen“ (ab macOS 26)."),
                ("Transkript", "Rechtsklick auf eine Ton- oder Videodatei (z. B. Sprachmemo, M4A, MP3, WAV, MP4, MOV) → „Transkript erstellen“ → Sprache wählen. macOS schreibt ganz auf deinem Mac ab, was gesagt wurde; „Name Transkript.txt“ landet neben dem Original und gleich darunter in der Ablage. Bei Aufnahmen aus Nimble steht „Ich“ (Mikrofon) oder „Andere“ (Ton vom Mac) vor jedem Absatz, bei anderen Dateien nur Zeit und Text. Rechtsklick auf die Textdatei → „Text kopieren“ für Claude oder ChatGPT. Fehlt das Sprachmodell, fragt Nimble vorher."),
                ("Rückgängig", "Nach dem Packen, Umwandeln oder Bearbeiten erscheint oben neben dem × ein Pfeil ↶. Er holt die ursprünglichen Dateien zurück in die Ablage und räumt das Ergebnis weg – auch mehrere Schritte nacheinander."),
                ("Ergebnisse", "Ein Ergebnis ersetzt die Dateien in der Ablage, die Originale bleiben unverändert. Die Ergebnisse liegen in einem Arbeitsordner, der beim Start von Nimble geleert wird – also vorher an ihr Ziel ziehen."),
                ("Ordner im Dock", "Lege dir deine meistgenutzten Ordner in ein Dock. Dateien aus der Ablage dann einfach auf das passende Ordnersymbol ziehen."),
                ("⌘X im Finder", "Dateien im Finder markieren, ⌘X drücken, im Zielordner ⌘V: Die Dateien werden verschoben statt kopiert. Ein kurzer Hinweis unten bestätigt das Ausschneiden. Beim Umbenennen bleibt ⌘X normal. Abschaltbar unter Einstellungen → Ablage (braucht „Bedienungshilfen“)."),
            ]),
        GuideSection(
            id: "bildschirmfoto", title: "Bildschirmfotos", symbol: "camera.viewfinder",
            intro: "Nimble nimmt selbst Bildschirmfotos auf und übernimmt die von macOS.",
            points: [
                ("Aufnehmen", "Kürzel (Standard ⌘⇧2) oder Menüleiste → „Bildschirmfoto aufnehmen“. Bereich mit der Maus aufziehen, Leertaste nimmt ein ganzes Fenster, esc oder Rechtsklick bricht ab."),
                ("Eingefroren", "Im Moment des Kürzels hält Nimble den Bildschirm fest (leicht abgedunkelt). So erwischst du auch offene Menüs, Hover-Effekte oder ein bestimmtes Videobild. Abschaltbar: Einstellungen → Zwischenablage → „Bildschirm beim Auswählen einfrieren“ – dann wählst du wie bei macOS auf dem laufenden Bildschirm."),
                ("Danach", "Das Bild öffnet sich im Bearbeitungsfenster. „OK“ legt es in die Zwischenablage. Ohne Bearbeiten geht es direkt in die Zwischenablage (einstellbar)."),
                ("Freigabe", "Beim ersten Mal fragt macOS nach „Bildschirmaufnahme“. Ohne diese Freigabe zeigt das Bild nur den Schreibtisch."),
                ("macOS-Bildschirmfotos", "Mit ⌘⇧3, ⌘⇧4 oder ⌘⇧5 aufgenommene Bilder erscheinen automatisch unter „Bilder“ in der Zwischenablage (abschaltbar)."),
            ]),
        GuideSection(
            id: "editor", title: "Bildbearbeitung", symbol: "pencil.tip.crop.circle",
            intro: "Öffnet sich nach einem Bildschirmfoto oder per Rechtsklick → Bearbeiten auf einem Bild. Die Werkzeugleiste von links nach rechts:",
            points: [
                ("⊗ Verwerfen", "Schließt ohne zu übernehmen (fragt nach, wenn du schon etwas eingezeichnet hast). Auch esc."),
                ("Rechteck, Ellipse, Linie, Pfeil", "Mit der Maus aufziehen. Mit ⇧ entstehen Quadrate und Kreise, Linien und Pfeile rasten auf 45° ein. Tasten: R, O, L, A."),
                ("Stift (S)", "Frei zeichnen. Breit und mit 40 % Deckkraft wird er zum Textmarker, der Text darunter bleibt lesbar."),
                ("Radiergummi (E)", "Radiert Markierungen weg, das Bild selbst bleibt unberührt – auch Verpixeltes wird wieder sichtbar. Mit weniger als 100 % verblasst eine Markierung nur teilweise. ⌘Z nimmt einen Radier-Strich zurück."),
                ("Verpixeln (P)", "Bereich aufziehen – Namen, Adressen oder Kontonummern werden unkenntlich."),
                ("Text (T)", "Ins Bild klicken, tippen, ↩ übernimmt, esc bricht ab."),
                ("Rahmen", "Menü mit Hintergrund (Verläufe, Hellgrau, Weiß, Dunkel oder eigene Farbe) und Abstand (schmal, mittel, breit). Das Bild bekommt runde Ecken und einen weichen Schatten – schön für Präsentationen. „Ohne Rahmen“ schaltet ihn ab."),
                ("Farbe", "Der Farbkreis öffnet die Farben, „Andere Farbe …“ jede beliebige."),
                ("Stärke und Deckkraft", "Gelten wie die Farbe für alle Werkzeuge: Der Knopf neben der Farbe zeigt den Strich so, wie er gerade gezeichnet wird – Klick öffnet fünf Stärken (Tasten 1–5; beim Text die Schriftgröße) und fünf Stufen Deckkraft. Dasselbe Menü öffnet der kleine Pfeil ▾ an einem Werkzeug, noch ein Klick auf das gewählte Werkzeug oder ein Rechtsklick. Nur der Radiergummi hat eigene Werte (Größe und wie stark er radiert)."),
                ("Rückgängig", "Nimmt die letzte Markierung zurück (auch ⌘Z oder ⌫); ⌘⇧Z stellt sie wieder her."),
                ("Text erkennen", "Liest den Text im Bild (offline) und kopiert ihn in die Zwischenablage."),
                ("Anheften", "Das fertige Bild schwebt danach als kleines Fenster über allen anderen Fenstern – praktisch zum Abtippen oder Vergleichen. Verschieben durch Ziehen, Größe am Rand ändern, schließen mit × oder Doppelklick, Rechtsklick → Kopieren."),
                ("Teilen und Sichern", "Teilen über AirDrop, Mail und Co. Sichern in „Downloads“, auf dem Schreibtisch oder an einem Ort deiner Wahl (⌘S)."),
                ("OK", "Übernimmt das Bild in die Zwischenablage (↩ oder ⌘C) – es steht dann auch im Verlauf unter „Bilder“."),
            ]),
        GuideSection(
            id: "systemwerte", title: "Systemwerte", symbol: "gauge.with.dots.needle.33percent",
            intro: "Kleine Anzeige in der Menüleiste: CPU, GPU, Arbeitsspeicher, freier Festplattenspeicher, Akku und Lüfter – jeweils einzeln ein- und ausschaltbar unter Einstellungen → Systemwerte.",
            points: []),
        GuideSection(
            id: "mikrofon", title: "Mikrofon", symbol: "mic",
            intro: "Ein Mikrofon-Symbol in der Menüleiste, damit du jederzeit nachsehen kannst, welches Mikrofon gerade aufnimmt. Einschalten unter Einstellungen → Allgemein → Module → Mikrofon.",
            points: [
                ("Nachsehen", "Klick auf das Symbol: Alle Mikrofone stehen in der Liste. Hell ist jedes, das gerade aufnimmt – darunter steht, für welche App (z. B. Zoom, Firefox). Die übrigen sind ausgegraut."),
                ("Auch wenn Apps selbst wählen", "Zoom, Google Meet oder Claude haben oft eine eigene Mikrofon-Wahl. Die Liste zeigt trotzdem, welches Mikrofon wirklich aufnimmt – nicht nur das, was in macOS eingestellt ist."),
                ("Umstellen", "Der gefüllte Kreis markiert die Toneingabe von macOS. Ein Klick auf ein anderes Mikrofon stellt sie um, der Regler oben ihre Lautstärke – wie im Ton-Menü von macOS. Apps mit eigener Wahl bleiben dabei bei ihrem Mikrofon."),
                ("Per Kürzel", "⌃⌥M öffnet das Menü, ohne mit der Maus nach oben zu fahren. Ändern unter Einstellungen → Allgemein → Mikrofon. Ist das Symbol gerade nicht zu sehen (volle Menüleiste, Kamera-Aussparung), öffnet sich das Menü an der Maus."),
                ("Gut zu wissen", "Nimble öffnet dafür kein Mikrofon und hört nichts mit, eine Freigabe ist nicht nötig. Funkmikrofone mit zwei Sendern (z. B. DJI Mic) meldet macOS als ein Gerät. Verschieben: mit gedrückter ⌘-Taste an eine andere Stelle der Menüleiste ziehen."),
            ]),
        GuideSection(
            id: "aufnahme", title: "Bildschirmaufnahme", symbol: "record.circle",
            intro: "Bereich, Fenster oder ganzen Bildschirm als Video aufnehmen – mit deiner Stimme und dem Ton des Macs (z. B. andere im Meeting). Einschalten unter Einstellungen → Allgemein → Module, starten mit ⌃⌥R oder über das Menü. Ab macOS 15.",
            points: [
                ("Auswählen", "Oben erscheint eine Leiste: Bereich aufziehen, Fenster anklicken oder Bildschirm anklicken. In der Mitte eines markierten Bereichs steht ✥: innen greifen und verschieben, der Zeiger bleibt dabei der normale Pfeil. An den Griffen an Ecken und Kanten ziehst du ihn größer oder kleiner. esc während des Ziehens setzt den Bereich zurück. Daneben aufziehen = neuer Bereich. Im Mikrofon-Menü wählst du das Mikrofon (oder keins) – die Welle daneben zeigt sofort, ob Ton ankommt. Systemton schaltest du dort ein und aus. Die Leiste rückt aus der Markierung heraus und lässt sich am Rand verschieben; sie ist nie im Video. ↩ startet, esc bricht ab."),
                ("iPhone", "„iPhone“ in der Leiste nimmt den Bildschirm eines iPhones oder iPads auf – wie in QuickTime. Gerät per Kabel anstecken und entsperren, beim ersten Mal auf dem iPhone „Vertrauen“ tippen; nach ein paar Sekunden erscheint sein Bild live in einem Fenster auf dem Mac. ↩ startet die Aufnahme. Aufgenommen wird der Ton des iPhones, solange das Lautsprecher-Symbol in der Leiste an ist; dein Mikrofon kommt auf Wunsch getrennt dazu – zum Erklären einer App. Der Lautsprecher-Knopf im Vorschau-Fenster spielt den iPhone-Ton zusätzlich am Mac ab (anfangs aus, wenn das Mikrofon läuft – sonst nähme es ihn ein zweites Mal auf). Das Fenster darf überall hin, es dreht sich mit dem iPhone; wird das iPhone gedreht, behält das Video seine Form und zeigt das quere Bild mit schwarzen Rändern. Beim ersten Mal fragt macOS nach dem Kamera-Zugriff: Darüber gibt es den iPhone-Bildschirm frei. Die Bildschirm-Freigabe braucht es dafür nicht. Mehrere Geräte angesteckt? Daneben wählst du, welches."),
                ("Nur Ton", "„Nur Ton“ in der Leiste nimmt Mikrofon und Systemton ohne Bild auf – ideal für Calls, die du später nur nachlesen willst. Die Datei ist klein (etwa 100 MB pro Stunde statt mehrerer GB), der Mac bleibt ruhig, und was auf dem Bildschirm zu sehen war, landet nicht in der Datei. Die Aufnahme liegt beim Stoppen sofort fertig als „Tonaufnahme … .m4a“ in deinem Ordner – ohne Export. „Transkript“ in der Steuerleiste schreibt sie gleich ab (▾ für eine andere Sprache), danach kopiert „Text kopieren“ den Text. Mikrofon und Systemton bleiben getrennt gespeichert, das Transkript weiß also, wer spricht. Die Freigabe „Bildschirm- & Systemaudioaufnahme“ braucht es trotzdem, weil macOS den Ton des Macs nur so herausgibt."),
                ("Leuchtender Rahmen", "Während der Aufnahme leuchtet ein Rahmen um genau den Teil, der aufgenommen wird (neongrün oder gold). Bei Pause wird er orange. Rahmen und Steuerleiste sind selbst nicht im Video. Bei einem Fenster wandert der Rahmen mit, wenn du das Fenster verschiebst – aufgenommen wird immer das ganze Fenster."),
                ("Steuerleiste", "Zeigt die Laufzeit und als kleine Tonwelle, ob Mikrofon und Systemton gerade Ton liefern. Klick auf das Mikrofon- oder Lautsprecher-Symbol schaltet die Quelle stumm (rot) und wieder ein – stumm wird Stille aufgenommen, nichts sonst. Der kleine Pfeil ▾ neben dem Mikrofon wechselt das Mikrofon, ohne die Aufnahme zu unterbrechen. Eine Quelle, die beim Start aus war, bleibt aus. Pause und Stopp dort, im roten Symbol in der Menüleiste oder mit dem Kürzel. Mit gedrückter Maustaste schiebst du die Leiste beiseite, falls sie etwas verdeckt."),
                ("Mauszeiger", "Den Zeiger wählst du erst beim Exportieren: Pfeil (vorausgewählt, so wie er war), Zeigepunkt in beliebiger Farbe mit schwarzem Rand und einem Kreis bei jedem Klick – ideal für Hilfevideos – oder ohne Zeiger. Dafür nimmt Nimble ohne Zeiger auf und merkt sich nur den Weg der Maus. Ist das Fenster nach der Aufnahme ausgeschaltet, bleibt der normale Pfeil gleich im Video."),
                ("Wach bleiben und Höchstdauer", "Der Mac schläft während der Aufnahme nicht ein. Ist die Höchstdauer erreicht (frei einstellbar, Standard 60 Minuten), fragt die Steuerleiste: weiter aufnehmen oder beenden und sichern. Sie zeigt, wie groß die Aufnahme bisher ist, wie viel Platz die nächste Runde etwa braucht und wie viel danach auf dem Laufwerk frei bleibt. Die Aufnahme läuft währenddessen weiter; ohne Antwort wird nach 5 Minuten gesichert. „Weiter aufnehmen“ fragt nach derselben Zeit wieder."),
                ("Sicher gegen Abbrüche", "Nimble schreibt alle 2 Sekunden einen Zwischenstand. Stürzt etwas ab oder geht der Strom aus, stellt Nimble die Aufnahme beim nächsten Start wieder her."),
                ("Nach der Aufnahme", "Es öffnet sich ein Fenster zum Schneiden und Exportieren. Aufgenommen wurde in hoher Qualität – erst jetzt wählst du in Ruhe: Video als MP4 oder MOV mit Auflösung (Original, 1080p, 720p) und Qualität (hoch, mittel, klein), oder nur den Ton als M4A oder WAV. Die geschätzte Dateigröße steht darüber. Du kannst mehrmals exportieren, z. B. Video und Ton. Das × im Fortschritt (oder esc) bricht einen laufenden Export ab – die halbe Datei wird gelöscht, deine Schnitte bleiben."),
                ("Schneiden", "Die Zeitleiste zeigt das Ergebnis: oben das Bild, darunter Mikrofon und Systemton als Wellenform. Klick setzt die rote Linie, S schneidet dort. Einen Teil im Bild anklicken und ⌫ – schon ist er weg, Bild und Ton zusammen. ←/→ gehen ein Bild weiter (mit ⇧ eine Sekunde), ↑/↓ springen von Schnitt zu Schnitt, ⌘Z nimmt zurück, Leertaste spielt ab. Zum Vergrößern zwei Finger auseinander, ⌘+ oder der Regler; Rechtsklick bietet Schneiden und Löschen an."),
                ("Bild oder Ton allein", "Ein Klick wählt genau die Spur, auf die du klickst. Eine Tonspur ganz stumm schaltest du mit dem Lautsprecher-Symbol links an der Spur. Eine einzelne Stelle machst du still, indem du sie anklickst und ⌫ drückst (oder per Rechtsklick) – das Video läuft weiter (ein Räuspern, ein Klingeln). Im Bild hält „Standbild“ (F) das Bild an, während der Ton weiterläuft – z. B. wenn du kurz etwas Privates zeigst oder suchst. „Bild zurückholen“ bzw. Rechtsklick → „Ton zurückholen“ macht es rückgängig. Mikrofon und Systemton lassen sich außerdem leiser, ganz stumm oder lauter stellen – so exportierst du z. B. nur deine Stimme. Die Mitte des Reglers ist 100 %, nach rechts geht es bis 400 % (etwa viermal so laut) für leise Gesprächspartner. Laute Stellen drückt Nimble dabei sanft zusammen, damit nichts übersteuert; Vorschau und Export klingen gleich."),
                ("Fingertipps", "Bei iPhone-Aufnahmen sieht man nicht, wo getippt wurde – das iPhone meldet Berührungen nicht an den Mac. Im Editor holst du das nach: Video an die Stelle fahren, an der du tippst, und ins Bild klicken. Dort erscheint im Video eine Fingerkuppe mit einem Ring, der sich ausbreitet (0,7 Sekunden). Ein sichtbarer Tipp lässt sich an eine andere Stelle ziehen oder per Klick entfernen, ⌘Z nimmt jeden Schritt zurück. Punkte unten in der Bildspur zeigen, wo Tipps liegen; „Alle entfernen“ und die Farbe stehen rechts unter „Fingertipps“. Das geht in jedem Video, auch in Mac-Aufnahmen."),
                ("Bereich unscharf machen", "Soll etwas im Video nicht zu lesen sein? Fahr an die Stelle, an der es auftaucht, und zieh mit der Maus ein Rechteck darüber. Der Bereich ist ab dort unscharf, zuerst für 3 Sekunden – alles davor bleibt, wie es war. Bewegt sich der Inhalt, z. B. beim Scrollen: Fahr an den Anfang, halte „Halten“ unter dem Bereich gedrückt und schieb die Maus mit. Das Video läuft, der Bereich folgt dir, und beim Loslassen endet er. War ein Versuch zu ungenau, einfach noch einmal halten oder ⌘Z. Den Bereich ziehen verschiebt ihn, die Ecken ändern die Größe, der Papierkorb oder ⌫ löscht ihn. In der Zeitleiste zeigt ein blauer Balken, wie lange er gilt; Anfang und Ende lassen sich ziehen. Mehrere Bereiche gehen auch gleichzeitig. Das Tropfen-Symbol wechselt zu „Schwarz“ – für Passwörter und Kontonummern die sicherste Wahl. Unkenntlich ist die Stelle im exportierten Video; schau es kurz durch, bevor du es weitergibst."),
                ("Lautstärke je Teil", "Jeder Teil einer Tonspur hat eine eigene Lautstärke-Linie – die Mitte ist 100 %. Schneide z. B. mit S dort, wo du zu sprechen beginnst, und zieh im Systemton die Linie dahinter mit der Hand nach unten: Nur dieser Teil wird leiser, deine Stimme bleibt gut hörbar. Nach oben geht es bis 400 %, ein Doppelklick auf die Linie setzt sie auf 100 % zurück. Die Punkte an den Enden der Linie ziehst du nach innen, um den Ton dort weich ein- oder auszublenden; Rechtsklick bietet „Weich einblenden“, „Weich ausblenden“ und „Lautstärke hier zurücksetzen“. Die Wellenform zeigt, wie laut der Teil im Export klingt, ⌘Z nimmt jede Änderung zurück. Der Regler links an der Spur gilt zusätzlich für die ganze Spur."),
                ("Dateiname", "Über dem Export-Knopf steht das Feld „Name“: Was du dort eingibst, wird der Dateiname – für „Video exportieren“, „Sofort sichern“, Ton und Transkript („… Transkript.txt“). Leer gelassen heißt die Datei wie bisher, z. B. „Bildschirmaufnahme 2026-12-09 um 11.20.02“. Die Endung setzt Nimble selbst; gibt es den Namen schon, hängt Nimble eine Zahl an, statt zu überschreiben. Solange du im Feld schreibst, gelten Leertaste, S und ⌫ dem Text – ↩ oder esc beendet die Eingabe."),
                ("Sofort sichern", "Für Calls und Meetings: „Sofort sichern“ unter dem Export-Knopf legt das Video ohne Wartezeit in deinen Ordner – genau so, wie es aufgenommen wurde, nur ohne Mauszeiger. Das geht, solange du nichts geändert hast (Schnitt, Lautstärke, Fingertipps, Unschärfe); sonst bitte exportieren. Das Fenster bleibt offen, z. B. für das Transkript."),
                ("Transkript für ein Protokoll", "Format „Nur Text · Transkript“ wählen, Sprache einstellen, „Transkribieren“ – macOS schreibt ab, was gesagt wurde, und legt eine Textdatei neben deine Aufnahmen. Das passiert ganz auf deinem Mac, nichts wird gesendet, und es geht schnell: etwa eine Minute für einen einstündigen Call. Weil Mikrofon und Systemton getrennt aufgenommen sind, steht „Ich“ (Mikrofon) oder „Andere“ (Ton vom Mac) vor jedem Absatz, dazu die Zeit. „Kopieren“ legt den Text in die Zwischenablage – in Claude oder ChatGPT einfügen oder die Datei hineinziehen und z. B. schreiben: „Erstelle daraus ein Protokoll mit Entscheidungen und Aufgaben.“ Schnitte und stumme Stellen gelten auch hier. Fehlt für eine Sprache das Sprachmodell, fragt Nimble, ob macOS es einmalig von Apple laden soll. Ab macOS 26."),
                ("Ablauf nach einem Call", "1. Aufnahme beenden – das Fenster öffnet sich. 2. „Sofort sichern“ – das Video ist in deinem Ordner. 3. „Nur Text · Transkript“ → „Transkribieren“. 4. Fenster schließen. Zusammen dauert das bei einer Stunde Call etwa eine Minute."),
                ("Fenster schließen", "Ist das Video gesichert (Export oder „Sofort sichern“), räumt Nimble die Zwischendatei weg. Sonst fragt Nimble: weiter bearbeiten, sofort sichern oder verwerfen – auch wenn schon ein Transkript oder nur der Ton exportiert ist. Wer das Fenster nicht will (z. B. bei langen Meetings), schaltet es unter Einstellungen → Aufnahme ab – dann wird gleich in Originalqualität gesichert, mit normalem Pfeil."),
                ("Einverständnis", "Andere in einem Meeting aufzuzeichnen ist nur mit deren Einverständnis erlaubt."),
            ]),
        GuideSection(
            id: "makros", title: "Makros", symbol: "wand.and.stars",
            intro: "Ein Makro führt mehrere Schritte mit einem Tastenkürzel aus – z. B. einen Slack-Channel öffnen und deinen Text mit dem kopierten Link einsetzen. Einschalten unter Einstellungen → Allgemein → Module → Makros.",
            points: [
                ("Nachricht in Slack vorbereiten", "Die Vorlage braucht den Link zum Channel (app.slack.com im Browser öffnen, Channel anklicken, Adresse kopieren), auf Wunsch einen Namen zum Erwähnen und deinen Text. Danach: Link kopieren, Kürzel drücken, Text anpassen, selbst abschicken."),
                ("Kopierten Text einsetzen", "{zwischenablage} im Text wird durch das ersetzt, was du zuletzt kopiert hast. Danach liegt es wieder in der Zwischenablage."),
                ("Eigene Schritte", "Mit „Leeres Makro“ stellst du die Schritte selbst zusammen: Zwischenablage prüfen, Link oder App öffnen, warten, Eingabefeld ansteuern, tippen, einfügen, Taste drücken. Apple-Kurzbefehle startest du mit dem Link shortcuts://run-shortcut?name=NAME."),
                ("Kachel im Dock", "Rechtsklick auf ein Dock → Hinzufügen → „Makro“ (oder im Makro unter „Kachel im Dock“): Ein Klick auf die Kachel startet das Makro, auch ohne Tastenkürzel. Symbol und Farbe änderst du per Rechtsklick → „Symbol ändern …“."),
                ("Sicher", "Makros drücken nie die Return-Taste und führen keine Skripte aus. Kommt unterwegs eine andere App nach vorn, bricht Nimble ab. Ein zweiter Druck auf das Kürzel stoppt das Makro."),
                ("Klappt nicht?", "Landet der Text im falschen Channel, stell unter „Wartezeit für Slack“ mehr Zeit ein. Zum Tippen und Einfügen braucht Nimble die Freigabe „Bedienungshilfen“."),
            ]),
        GuideSection(
            id: "freigaben", title: "Freigaben und Datenschutz", symbol: "lock.shield",
            intro: "Manche Funktionen brauchen eine Freigabe in Systemeinstellungen → Datenschutz & Sicherheit.",
            points: [
                ("Bedienungshilfen", "Für direktes Einfügen, #Kürzel in jeder App, Kürzel mit Maustasten, Makros und die Hinweis-Punkte an App-Symbolen."),
                ("Bildschirm- & Systemaudioaufnahme", "Für Bildschirmfotos und Bildschirmaufnahmen mit Nimble."),
                ("Mikrofon", "Nur für Bildschirmaufnahmen mit eingeschaltetem Mikrofon – macOS fragt beim ersten Mal."),
                ("Deine Daten", "Docks, Verlauf und Bilder liegen nur auf deinem Mac (~/Library/Application Support/Nimble). Passwort-Apps zeichnet die Zwischenablage nie auf; weitere Apps lassen sich ausschließen."),
                ("Sichern und Update", "Einstellungen → Allgemein → „Einstellungen sichern …“ bzw. laden. Nach neuen Versionen sucht Nimble einmal am Tag selbst bei GitHub (abschaltbar unter Allgemein → Updates), sonst Menü → „Nach Updates suchen …“. Installiert wird nur, was die Nimble-Signatur trägt."),
                ("Absturzbericht", "Stürzt Nimble ab, legt macOS einen Bericht an. Beim nächsten Start zeigt Nimble ihn in Kurzform – nur Version, macOS, Mac-Modell und die Programmstellen, keine Dateien, Namen oder Inhalte. „Auf GitHub melden“ öffnet ein vorausgefülltes Issue im Browser, das du selbst abschickst; „Kopieren“ legt den Text z. B. für das Kontaktformular bereit. Gesendet wird nichts von selbst. Später geht es auch über „Absturz melden …“ ganz unten in der Anleitung."),
            ]),
    ]
}

struct GuideView: View {
    @ObservedObject private var sel = SettingsSelection.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Anleitung").font(.title2.weight(.semibold))
                        Text("Was Nimble kann und wie es geht. Kapitel anklicken springt direkt dorthin.")
                            .foregroundStyle(.secondary)
                        // Inhaltsverzeichnis
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 6) {
                            ForEach(GuideContent.sections) { section in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(section.id, anchor: .top) }
                                } label: {
                                    Label(section.title, systemImage: section.symbol)
                                }
                                .buttonStyle(.link)
                            }
                        }
                        .padding(.top, 4)
                    }
                    ForEach(GuideContent.sections) { section in
                        sectionView(section).id(section.id)
                    }
                    about
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { jump(proxy) }
            .onChange(of: sel.guideSection) { _, _ in jump(proxy) }
        }
    }

    /// Copyright und Kontakt am Ende der Anleitung
    private var about: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("© \(String(Updater.copyrightYear)) Florian Stangl · Nimble ist handgemacht und frei verschenkt: ohne kommerzielle Absicht gebaut, kostenlos und quelloffen (MIT-Lizenz).")
            HStack(spacing: 14) {
                Link("Kontaktformular", destination: Updater.contactForm)
                Link("leben-offroad.de", destination: Updater.website)
                Link("Nimble auf GitHub", destination: URL(string: "https://github.com/\(UpdateCheck.repo)")!)
                Button("Absturz melden …") { CrashReport.showLatest() }
                    .buttonStyle(.link)
                    .help("Zeigt den Bericht zum letzten Absturz von Nimble (falls es einen gab) und lässt dich ihn melden.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
    }

    private func jump(_ proxy: ScrollViewProxy) {
        guard let id = sel.guideSection else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            proxy.scrollTo(id, anchor: .top)
            sel.guideSection = nil
        }
    }

    private func sectionView(_ section: GuideSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(section.title, systemImage: section.symbol)
                .font(.title3.weight(.semibold))
            Text(section.intro)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(section.points.enumerated()), id: \.offset) { _, point in
                VStack(alignment: .leading, spacing: 2) {
                    Text(point.0).font(.callout.weight(.semibold))
                    Text(point.1)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(Color.accentColor.opacity(0.5)).frame(width: 2)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}
