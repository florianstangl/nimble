# Erzeugt das Hintergrundbild für das DMG-Fenster (1x und 2x).
# Aufruf: python3 Installer/hintergrund.py   (braucht Pillow; nimmt Inter, sonst die macOS-Systemschrift)
from PIL import Image, ImageDraw, ImageFont
import os

W, H = 640, 480
HERE = os.path.dirname(os.path.abspath(__file__))

INTER = {
    'b': '/usr/share/fonts/opentype/inter/Inter-Bold.otf',
    's': '/usr/share/fonts/opentype/inter/Inter-SemiBold.otf',
    'r': '/usr/share/fonts/opentype/inter/Inter-Regular.otf',
}
SF = '/System/Library/Fonts/SFNS.ttf'
SF_WEIGHT = {'b': 'Bold', 's': 'Semibold', 'r': 'Regular'}


def font(w, s):
    if os.path.exists(INTER[w]):
        return ImageFont.truetype(INTER[w], s)
    f = ImageFont.truetype(SF, s)
    f.set_variation_by_name(SF_WEIGHT[w])
    return f


BLUE = (0, 122, 255)
BG = (255, 255, 255)   # weiß – so geht das Bild nahtlos in das Finder-Fenster über
DARK = (28, 30, 38)
TEXT = (40, 42, 50)
GREY = (110, 114, 125)


def render(k):
    im = Image.new('RGB', (W * k, H * k), BG)
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(30)), "Nimble installieren", font=font('b', S(21)), fill=DARK, anchor='mm')
    # Pfeil zwischen App (170,128) und Programme (470,128)
    y = S(128)
    d.line([(S(240), y), (S(385), y)], fill=BLUE, width=S(6))
    d.polygon([(S(400), y), (S(378), y - S(14)), (S(378), y + S(14))], fill=BLUE)
    d.text((S(320), S(104)), "1. hineinziehen", font=font('s', S(13)), fill=BLUE, anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(20), S(214), S(W - 20), S(H - 16)], radius=S(14), fill=(245, 246, 249))
    d.text((S(38), S(230)), "2. Beim ersten Start einmalig freischalten:", font=font('b', S(14)), fill=DARK)

    def bullet(n, y):
        cx, cy = S(50), S(y) + S(9)
        d.ellipse([cx - S(12), cy - S(12), cx + S(12), cy + S(12)], fill=BLUE)
        d.text((cx, cy), n, font=font('b', S(13)), fill='white', anchor='mm')

    def t(x, y, txt, f='r', size=13.5, col=TEXT):
        d.text((S(x), S(y)), txt, font=font(f, S(size)), fill=col)

    bullet("a", 264)
    t(74, 262, "Nimble in „Programme“ öffnen. macOS meldet „nicht geöffnet“")
    t(74, 280, "– einfach auf „Fertig“ klicken.")
    bullet("b", 314)
    t(74, 312, "Systemeinstellungen → Datenschutz & Sicherheit → ganz unten")
    t(74, 330, "„Dennoch öffnen“ klicken und bestätigen.", f='s')
    bullet("c", 364)
    t(74, 362, "Fertig. Nimble richtet sich selbst ein und startet ab jetzt")
    t(74, 380, "wie jede andere App.")
    t(38, 422, "Warum? Nimble ist nicht bei Apple registriert – das ist alles.",
      size=12, col=GREY)
    t(38, 438, "Klappt es nicht, steht der Notfallweg in der Anleitung „?“ oben rechts.",
      size=12, col=GREY)
    return im


render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
