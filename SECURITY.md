# Sicherheit

Nimble ist kostenlos und quelloffen. Hier steht, was die App tut, was sie nicht tut und wie du das selbst nachprüfen kannst.

Ein offizielles Zertifikat „virenfrei“ gibt es für Mac-Apps nicht, weder von Apple noch von GitHub. Deshalb ist hier alles so beschrieben, dass du es selbst prüfen kannst.

## Was Nimble nicht tut

- **Kein Konto, kein Tracking, keine Werbung, keine Analyse.** Es gibt keinen Server, an den Nimble etwas schickt.
- **Keine Daten ins Netz.** Docks, Zwischenablage, Pins, Bildschirmfotos und Aufnahmen bleiben auf deinem Mac
  (`~/Library/Application Support/Nimble` und die Ordner, die du selbst wählst).
- **Keine Passwörter im Verlauf.** Inhalte, die Passwortmanager als vertraulich markieren, zeichnet die Zwischenablage
  nie auf. Einzelne Apps lassen sich zusätzlich ausschließen.
- **Nichts im Hintergrund nachladen.** Nimble lädt keinen Code aus dem Netz nach und führt keine fremden Skripte aus.

## Die einzige Verbindung ins Netz

Die Update-Suche, höchstens einmal am Tag:

1. Eine Anfrage an `https://api.github.com/repos/florianstangl/nimble/releases/latest`, ohne Daten über dich,
   deinen Mac oder deine Inhalte.
2. Nur wenn du einem Update zustimmst: der Download der neuen DMG von GitHub.

Außerdem, nur auf deine Zustimmung: Fehlt für das Transkript einer Aufnahme das Sprachmodell einer Sprache, lädt
**macOS selbst** es einmalig von Apple (wie beim Diktieren). Nimble sendet dabei nichts; die Aufnahme und der Text
bleiben auf dem Mac, das Abschreiben läuft danach ohne Internet.

Absturzberichte: Ist Nimble abgestürzt, liest es beim nächsten Start den Bericht, den macOS dazu angelegt hat
(`~/Library/Logs/DiagnosticReports/Nimble-….ips`), und zeigt eine Zusammenfassung mit Version, macOS, Mac-Modell und
Programmstellen, ohne Pfade, Namen oder Inhalte. Gesendet wird nichts von selbst. „Auf GitHub melden“ öffnet nur deinen
Browser mit einem vorausgefüllten Issue, das du selbst abschickst oder verwirfst
([`CrashReport.swift`](Sources/Nimble/CrashReport.swift)).

Touchpad-Gesten: Nutzt ein Kürzel eine Geste, liest Nimble die Fingerlagen auf dem Trackpad über Apples interne
Bibliothek `MultitouchSupport` mit (dieselbe, die z. B. BetterTouchTool nutzt). Jedes Bild geht nur durch die
Gesten-Erkennung und wird sofort verworfen; nichts wird gespeichert oder gesendet, Eingaben werden nicht verändert.
Ohne Gesten-Kürzel bleibt das Mitlesen aus ([`Trackpad.swift`](Sources/Nimble/Trackpad.swift)).

Mikrofon-Symbol (Modul „Mikrofon“, anfangs aus): Beim Klick fragt Nimble macOS (CoreAudio), welche Mikrofone es gibt,
welches eingestellt ist und welche Apps gerade über welches Mikrofon aufnehmen. Dafür braucht es keine Freigabe; Nimble
öffnet dabei kein Mikrofon und hört nichts mit. Ein Klick auf ein Mikrofon stellt die Toneingabe von macOS um, der Regler
ihre Lautstärke. Gespeichert oder gesendet wird nichts ([`MicMenu.swift`](Sources/Nimble/MicMenu.swift)).

Makros (Modul „Makros“, anfangs aus): Ein Makro läuft nur, wenn du es startest. Es kann Links und Apps öffnen, Text
tippen oder einfügen und einige Tasten drücken, aber nicht die Return-Taste, und es führt keine Skripte aus. Links auf
Dateien sind gesperrt. Um das Eingabefeld zu finden, liest Nimble Art und Lage der Elemente im vorderen Fenster und danach
Textlänge und Cursorposition des Felds, keine Inhalte
([`FieldFinder.swift`](Sources/Nimble/FieldFinder.swift)). Öffnet ein Makro einen Link, geht der in die zuständige App (z. B. Browser oder Slack); steht im
Link der Platzhalter {zwischenablage}, bekommt diese App den kopierten Text. Nimble selbst sendet nichts. Deine Makros
liegen in `docks.json` und in gesicherten Einstellungen
([`Macros.swift`](Sources/Nimble/Macros.swift), [`MacroRunner.swift`](Sources/Nimble/MacroRunner.swift)).

Die Update-Suche lässt sich abschalten: Einstellungen → Allgemein → Updates. Im Quelltext steht sie in
[`UpdateCheck.swift`](Sources/Nimble/UpdateCheck.swift). Andere Netzzugriffe gibt es nicht. Prüfen kannst du das
mit einer Suche nach `URLSession` im Ordner `Sources`.

## Berechtigungen

Alle Berechtigungen sind freiwillig. Ohne sie fehlen nur die jeweiligen Funktionen.

| Berechtigung | Wofür |
|---|---|
| Bedienungshilfen | Direkt einfügen, #Kürzel, Doppeltipp, ⌘X im Finder, Makros, Hinweis-Punkte in Docks |
| Bildschirmaufnahme | Bildschirmfotos und Videos, nur wenn du sie startest |
| Mikrofon | Nur für Aufnahmen mit deiner Stimme. In der Auswahl hört Nimble mit, damit du siehst, ob Ton ankommt, und speichert dabei nichts |

## Echtheit einer Version prüfen

- **Signatur:** Jede offizielle Version ist mit dem Zertifikat „Nimble Signatur“ signiert. Die Update-Funktion
  installiert nur Dateien mit genau dieser Signatur. Prüfen kannst du sie im Terminal:
  ```
  codesign -dv --verbose=2 /Applications/Nimble.app
  ```
- **Prüfsumme:** Zu jedem Release steht die SHA-256-Prüfsumme der DMG in den Release-Notizen. Vergleichen kannst du
  sie so:
  ```
  shasum -a 256 ~/Downloads/Nimble.dmg
  ```
- **Virenscan:** Die Release-Notizen verlinken den Bericht von [VirusTotal](https://www.virustotal.com), wo rund
  70 Virenscanner die DMG prüfen. Du kannst die Prüfsumme dort auch selbst suchen oder die Datei hochladen.
- **Netzwerk selbst beobachten:** Mit einer Firewall wie [LuLu](https://objective-see.org/products/lulu.html)
  (kostenlos) oder Little Snitch siehst du, dass Nimble nur die Update-Suche bei GitHub aufruft.

## Warum Nimble nicht bei Apple registriert ist

Eine Notarisierung kostet 99 € im Jahr für ein Apple-Entwicklerkonto. Für ein kostenloses Werkzeug ist das bewusst
nicht vorgesehen. Deshalb muss man Nimble beim ersten Start einmal unter Systemeinstellungen → Datenschutz &
Sicherheit → „Dennoch öffnen“ freigeben.

Eine Notarisierung würde nur bedeuten, dass Apple die Datei automatisch auf bekannte Schadsoftware gescannt hat.
Eine Prüfung durch Menschen oder eine Aussage über Datenschutz ist damit nicht verbunden.

## Eine Sicherheitslücke melden

Bitte **nicht** als öffentliches Issue melden, sondern vertraulich:

- auf GitHub unter **Security → Report a vulnerability**
  ([direkt melden](https://github.com/florianstangl/nimble/security/advisories/new)), oder
- über das [Kontaktformular](https://kontakt.leben-offroad.de/kontakt.php).

Ich melde mich so schnell wie möglich und nenne dich auf Wunsch in den Release-Notizen. Unterstützt wird immer die
neueste Version.
