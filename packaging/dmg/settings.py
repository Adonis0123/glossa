"""Finder layout. dmgbuild supplies defines from the packaging script."""

format = "UDZO"
filesystem = "HFS+"
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]
background = defines["background"]
window_rect = ((160, 180), (600, 338))
icon_locations = {"Glossa.app": (148, 168), "Applications": (452, 168)}
icon_size = 104
text_size = 13
