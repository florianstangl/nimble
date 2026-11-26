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

BLUE = (0, 122, 255)
BG = (255, 255, 255)   # weiß – so geht das Bild nahtlos in das Finder-Fenster über
CMD = "xattr -cr /Applications/Dost.app; open -a Dost"


def render(k):
    im = Image.new('RGB', (W * k, H * k), BG)
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(30)), "Dost installieren", font=font('b', S(21)), fill=(28, 30, 38), anchor='mm')
    # Pfeil zwischen App (170,128) und Programme (470,128)
    y = S(128)
    d.line([(S(240), y), (S(385), y)], fill=BLUE, width=S(6))
    d.polygon([(S(400), y), (S(378), y - S(14)), (S(378), y + S(14))], fill=BLUE)
    d.text((S(320), S(104)), "1. hineinziehen", font=font('s', S(13)), fill=BLUE, anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(20), S(214), S(W - 20), S(H - 16)], radius=S(14), fill=(245, 246, 249))
    d.text((S(38), S(228)), "2. Einmalig freischalten – sonst blockiert macOS den Start:",
           font=font('b', S(14)), fill=(28, 30, 38))

    def bullet(n, y):
        cx, cy = S(50), S(y) + S(13)
        d.ellipse([cx - S(12), cy - S(12), cx + S(12), cy + S(12)], fill=BLUE)
        d.text((cx, cy), n, font=font('b', S(13)), fill='white', anchor='mm')

    t = lambda x, y, txt, f='r', size=13.5, col=(40, 42, 50): d.text((S(x), S(y)), txt, font=font(f, S(size)), fill=col)
    bullet("a", 258)
    t(74, 258, "Terminal öffnen: ⌘ + Leertaste drücken,")
    t(74, 276, "„Terminal“ tippen, Enter.")
    bullet("b", 306)
    t(74, 306, "Diese Zeile eintippen oder kopieren (aus „?“ oben rechts),")
    t(74, 324, "dann Enter drücken:")
    d.rounded_rectangle([S(74), S(346), S(W - 38), S(374)], radius=S(6), fill=(255, 255, 255),
                        outline=(0, 122, 255), width=max(1, S(1.5)))
    d.text((S(86), S(360)), CMD, font=font('m', S(13)), fill=(28, 30, 38), anchor='lm')
    bullet("c", 388)
    t(74, 388, "Dost startet. Ab jetzt öffnet es sich wie jede andere App.")
    t(38, 424, "Warum? Dost ist nicht bei Apple registriert. Der Befehl entfernt nur den",
      size=12, col=(110, 114, 125))
    t(38, 440, "Vermerk „aus dem Internet geladen“ – an deinem Mac wird nichts verstellt.",
      size=12, col=(110, 114, 125))
    return im

render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
