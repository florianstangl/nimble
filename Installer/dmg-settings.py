# Einstellungen für dmgbuild (https://dmgbuild.readthedocs.io)
# Aufruf siehe .github/workflows/build.yml
app = defines.get("app", "build/Dost.app")          # noqa: F821
bg = defines.get("bg", "build/hintergrund.tiff")     # noqa: F821
extra = defines.get("extra", "Installer")            # noqa: F821

format = "UDRW"          # beschreibbar – Symbole werden danach gesetzt, dann wird komprimiert
filesystem = "HFS+"
size = "40M"
files = [
    app,
    f"{extra}/Hilfe.txt",
    f"{extra}/Freigabe öffnen.webloc",
    f"{extra}/Terminal öffnen.webloc",
]
symlinks = {"Programme": "/Applications"}
hide_extensions = ["Dost.app", "Hilfe.txt", "Freigabe öffnen.webloc", "Terminal öffnen.webloc"]

background = bg
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
window_rect = ((200, 120), (680, 590))
default_view = "icon-view"
show_icon_preview = False
arrange_by = None
icon_size = 72
text_size = 12
icon_locations = {
    "Dost.app": (180, 150),
    "Programme": (500, 150),
    "Hilfe.txt": (632, 38),
    "Freigabe öffnen.webloc": (577, 362),
    "Terminal öffnen.webloc": (577, 490),
}
