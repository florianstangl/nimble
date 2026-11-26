# Erzeugt das Hintergrundbild für das DMG-Fenster (1x und 2x).
# Aufruf: python3 Installer/hintergrund.py   (braucht Pillow und die Schrift Inter)
from PIL import Image, ImageDraw, ImageFont
import os

W, H = 660, 540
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
    ("2", "Systemeinstellungen → Datenschutz & Sicherheit",
          "→ ganz nach unten → bei Dost „Dennoch öffnen“."),
    ("3", "Mit Passwort oder Touch ID bestätigen,",
          "dann noch einmal „Öffnen“. Fertig!"),
]

def render(k):
    im = Image.new('RGB', (W * k, H * k), (246, 247, 250))
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(30)), "Dost installieren", font=font('b', S(22)), fill=(28, 30, 38), anchor='mm')
    # Pfeil zwischen App (165,150) und Programme (495,150)
    y = S(150)
    d.line([(S(240), y), (S(405), y)], fill=(0, 122, 255), width=S(6))
    d.polygon([(S(420), y), (S(398), y - S(14)), (S(398), y + S(14))], fill=(0, 122, 255))
    d.text((S(W / 2), S(124)), "hineinziehen", font=font('s', S(13)), fill=(0, 122, 255), anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(24), S(238), S(W - 24), S(H - 24)], radius=S(14), fill=(255, 255, 255),
                        outline=(222, 225, 232), width=max(1, S(1)))
    d.text((S(44), S(258)), "Beim ersten Start – einmalig:", font=font('b', S(15)), fill=(28, 30, 38))
    y = S(292)
    for n, a, b in STEPS:
        cx, cy = S(56), y + S(14)
        d.ellipse([cx - S(13), cy - S(13), cx + S(13), cy + S(13)], fill=(0, 122, 255))
        d.text((cx, cy), n, font=font('b', S(14)), fill='white', anchor='mm')
        d.text((S(82), y), a, font=font('r', S(14)), fill=(40, 42, 50))
        d.text((S(82), y + S(19)), b, font=font('r', S(14)), fill=(40, 42, 50))
        y += S(50)
    d.text((S(44), y + S(4)), "Startet trotzdem nichts? Im Terminal eingeben (steht auch in „Anleitung.txt“):",
           font=font('s', S(12)), fill=(90, 94, 105))
    d.rounded_rectangle([S(44), y + S(26), S(W - 44), y + S(54)], radius=S(6), fill=(240, 242, 246))
    d.text((S(56), y + S(40)), "xattr -cr /Applications/Dost.app && open -a Dost",
           font=font('m', S(13)), fill=(28, 30, 38), anchor='lm')
    return im

render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
