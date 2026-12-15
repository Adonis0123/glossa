format = "UDZO"
filesystem = "HFS+"
files = [defines["app"], defines["guide"]]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]
background = defines["background"]
# WHY: Finder counts its title and path bars in the window height.
window_rect = ((160, 180), (640, 544))
icon_locations = {"Glossa.app": (160, 146), "Applications": (480, 146), "Help 安装帮助.pdf": (110, 368)}
icon_size = 96
text_size = 13
