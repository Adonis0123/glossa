import AppKit

// WHY: Glossa windows rely on the app menu to dispatch standard editing and window shortcuts.
enum MainMenu {
    @MainActor
    static func make(settingsTarget: AnyObject, settingsAction: Selector,
                     themeAction: Selector? = nil, currentTheme: ColorTheme = Theme.current) -> NSMenu {
        let menu = NSMenu()

        let app = NSMenu(title: UIStrings.appName)
        let settings = NSMenuItem(title: UIStrings.Menu.settings, action: settingsAction, keyEquivalent: ",")
        settings.target = settingsTarget
        app.addItem(settings)
        if let themeAction {
            let themeMenu = NSMenu(title: UIStrings.text("Color Theme", "主题颜色"))
            for option in ColorTheme.allCases {
                let choice = NSMenuItem(title: option.title, action: themeAction, keyEquivalent: "")
                choice.target = settingsTarget
                choice.representedObject = option.rawValue
                choice.state = option == currentTheme ? .on : .off
                themeMenu.addItem(choice)
            }
            app.addItem(submenu(themeMenu))
        }
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: UIStrings.Menu.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.addItem(submenu(app))

        let file = NSMenu(title: UIStrings.text("File", "文件"))
        let open = NSMenuItem(title: UIStrings.Menu.openImage, action: #selector(AppDelegate.chooseImage), keyEquivalent: "o")
        open.target = settingsTarget
        file.addItem(open)
        menu.addItem(submenu(file))

        let edit = NSMenu(title: UIStrings.text("Edit", "编辑"))
        edit.addItem(NSMenuItem(title: UIStrings.text("Undo", "撤销"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: UIStrings.text("Redo", "重做"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: UIStrings.text("Cut", "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: UIStrings.text("Copy", "复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: UIStrings.text("Paste", "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: UIStrings.text("Select All", "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        menu.addItem(submenu(edit))

        let window = NSMenu(title: UIStrings.text("Window", "窗口"))
        window.addItem(NSMenuItem(title: UIStrings.text("Close", "关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: UIStrings.text("Minimize", "最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        menu.addItem(submenu(window))
        return menu
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
