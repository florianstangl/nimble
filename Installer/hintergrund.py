# Erzeugt das Hintergrundbild für das DMG-Fenster (1x und 2x).
# Aufruf: python3 Installer/hintergrund.py   (braucht Pillow und die Schrift Inter)
from PIL import Image, ImageDraw, ImageFont
import os

W, H = 640, 480
HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = {
    'b': '/usr/share/fonts/opentype/inter/Inter-Bold.otf',
    's': '/usr/share/fonts/opentype/inter/Inter-SemiBold.otf',
    'r': '/usr/share/fonts/opentype/inter/Inter-Regular.otf',
    'm': '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
}

def font(w, s):
    return ImageFont.truetype(FONTS[w], s)

STEPS = [
    ("1", "Dost in „Programme“ doppelklicken. macOS meldet",
          "„Dost“ wurde nicht geöffnet. → Auf „Fertig“ klicken."),
    ("2", "Systemeinstellungen → Datenschutz & Sicherheit →",
          "ganz nach unten scrollen → bei Dost „Dennoch öffnen“."),
    ("3", "Mit Passwort oder Touch ID bestätigen,",
          "dann noch einmal „Öffnen“. Fertig!"),
]

BLUE = (0, 122, 255)
BG = (255, 255, 255)   # weiß – so geht das Bild nahtlos in das Finder-Fenster über


def render(k):
    im = Image.new('RGB', (W * k, H * k), BG)
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(30)), "Dost installieren", font=font('b', S(21)), fill=(28, 30, 38), anchor='mm')
    # Pfeil zwischen App (170,128) und Programme (470,128)
    y = S(128)
    d.line([(S(240), y), (S(385), y)], fill=BLUE, width=S(6))
    d.polygon([(S(400), y), (S(378), y - S(14)), (S(378), y + S(14))], fill=BLUE)
    d.text((S(320), S(104)), "hineinziehen", font=font('s', S(13)), fill=BLUE, anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(20), S(214), S(W - 20), S(H - 16)], radius=S(14), fill=(245, 246, 249))
    d.text((S(38), S(228)), "Beim ersten Start – einmalig:", font=font('b', S(14)), fill=(28, 30, 38))
    y = S(258)
    for n, a, b in STEPS:
        cx, cy = S(50), y + S(13)
        d.ellipse([cx - S(12), cy - S(12), cx + S(12), cy + S(12)], fill=BLUE)
        d.text((cx, cy), n, font=font('b', S(13)), fill='white', anchor='mm')
        d.text((S(74), y), a, font=font('r', S(13.5)), fill=(40, 42, 50))
        d.text((S(74), y + S(18)), b, font=font('r', S(13.5)), fill=(40, 42, 50))
        y += S(44)
    d.text((S(38), S(392)), "Startet trotzdem nichts? Terminal öffnen (⌘ Leertaste, „Terminal“),",
           font=font('r', S(12.5)), fill=(90, 94, 105))
    d.text((S(38), S(409)), "diese Zeile einfügen und Enter drücken:", font=font('r', S(12.5)), fill=(90, 94, 105))
    d.rounded_rectangle([S(38), S(430), S(W - 38), S(456)], radius=S(6), fill=(255, 255, 255))
    d.text((S(48), S(443)), "xattr -cr /Applications/Dost.app && open -a Dost",
           font=font('m', S(12.5)), fill=(28, 30, 38), anchor='lm')
    return im

render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
