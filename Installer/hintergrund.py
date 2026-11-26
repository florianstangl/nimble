# Erzeugt das Hintergrundbild für das DMG-Fenster (1x und 2x).
# Aufruf: python3 Installer/hintergrund.py   (braucht Pillow und die Schrift Inter)
from PIL import Image, ImageDraw, ImageFont
import os

W, H = 680, 590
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
    ("2", "Rechts auf „Freigabe öffnen“ klicken → ganz nach",
          "unten scrollen → bei Dost „Dennoch öffnen“."),
    ("3", "Mit Passwort oder Touch ID bestätigen,",
          "dann noch einmal „Öffnen“. Fertig!"),
]

BLUE = (0, 122, 255)


def render(k):
    im = Image.new('RGB', (W * k, H * k), (246, 247, 250))
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(34)), "Dost installieren", font=font('b', S(22)), fill=(28, 30, 38), anchor='mm')
    # Pfeil zwischen App (180,150) und Programme (500,150)
    y = S(150)
    d.line([(S(250), y), (S(415), y)], fill=BLUE, width=S(6))
    d.polygon([(S(430), y), (S(408), y - S(14)), (S(408), y + S(14))], fill=BLUE)
    d.text((S(340), S(124)), "hineinziehen", font=font('s', S(13)), fill=BLUE, anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(24), S(250), S(W - 24), S(H - 18)], radius=S(14), fill=(255, 255, 255),
                        outline=(222, 225, 232), width=max(1, S(1)))
    d.text((S(44), S(268)), "Beim ersten Start – einmalig:", font=font('b', S(15)), fill=(28, 30, 38))
    # rechte Spalte: dezente Fläche hinter den Link-Symbolen
    d.rounded_rectangle([S(522), S(318), S(632), S(436)], radius=S(12), fill=(236, 244, 255))
    d.rounded_rectangle([S(522), S(448), S(632), S(560)], radius=S(12), fill=(242, 243, 246))
    y = S(304)
    for n, a, b in STEPS:
        cx, cy = S(56), y + S(14)
        d.ellipse([cx - S(13), cy - S(13), cx + S(13), cy + S(13)], fill=BLUE)
        d.text((cx, cy), n, font=font('b', S(14)), fill='white', anchor='mm')
        d.text((S(82), y), a, font=font('r', S(14)), fill=(40, 42, 50))
        d.text((S(82), y + S(19)), b, font=font('r', S(14)), fill=(40, 42, 50))
        y += S(52)
    d.text((S(44), S(470)), "Startet trotzdem nichts?", font=font('s', S(13)), fill=(90, 94, 105))
    d.text((S(44), S(489)), "Rechts „Terminal öffnen“, diese Zeile einfügen, Enter:", font=font('r', S(13)), fill=(90, 94, 105))
    d.rounded_rectangle([S(44), S(514), S(506), S(542)], radius=S(6), fill=(240, 242, 246))
    d.text((S(54), S(528)), "xattr -cr /Applications/Dost.app && open -a Dost",
           font=font('m', S(12)), fill=(28, 30, 38), anchor='lm')
    return im

render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
