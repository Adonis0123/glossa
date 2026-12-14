"""Finder layout. dmgbuild supplies defines from the packaging script."""

format = "UDZO"
filesystem = "HFS+"
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]
background = defines["background"]
# Finder counts its title and path bars in the window height.
window_rect = ((160, 180), (600, 400))
icon_locations = {"Glossa.app": (148, 168), "Applications": (452, 168)}
icon_size = 104
text_size = 13
