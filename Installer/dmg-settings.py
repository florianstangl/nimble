# Einstellungen für dmgbuild (https://dmgbuild.readthedocs.io)
# Aufruf: dmgbuild -s Installer/dmg-settings.py -D app=build/Dost.app -D bg=build/hintergrund.tiff "Dost 0.14" Fertig/Dost_v0.14.dmg
import os

app = defines.get("app", "build/Dost.app")          # noqa: F821
bg = defines.get("bg", "build/hintergrund.tiff")     # noqa: F821
readme = defines.get("readme", "Installer/Anleitung.txt")  # noqa: F821

format = "UDZO"
filesystem = "HFS+"
size = None
files = [app, readme]
symlinks = {"Programme": "/Applications"}
hide_extensions = ["Dost.app"]

background = bg
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
window_rect = ((200, 120), (660, 540))
default_view = "icon-view"
show_icon_preview = False
arrange_by = None
icon_size = 96
text_size = 13
icon_locations = {
    "Dost.app": (165, 150),
    "Programme": (495, 150),
    "Anleitung.txt": (596, 58),
}
