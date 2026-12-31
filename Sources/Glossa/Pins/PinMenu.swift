import AppKit
import GlossaCore

// WHY: A menu item keeps its target weakly. The item itself holds this one through representedObject.
@MainActor
private final class PinMenuAction: NSObject {
    private let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    @objc func choose() { run() }

    static func item(_ title: String, _ symbol: String?, key: String = "", keys: NSEvent.ModifierFlags = [],
                     run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let action = PinMenuAction(run), item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: key)
        item.keyEquivalentModifierMask = keys
        item.target = action
        item.representedObject = action
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }
}

// WHY: Trackpads have no middle button and new users know no keys. Everything a pin can do is listed here with its shortcut.
@MainActor
enum PinMenu {
    static func make(for pin: PinModel, at point: CGPoint) -> NSMenu {
        let menu = NSMenu(), placement = pin.geometry.placement
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String?, _ command: PinCommand, key: String = "", keys: NSEvent.ModifierFlags = [],
                 isOn: Bool = false, isEnabled: Bool = true) {
            let item = PinMenuAction.item(title, symbol, key: key, keys: keys) { [weak pin] in pin?.perform(command, at: point) }
            item.state = isOn ? .on : .off
            item.isEnabled = isEnabled
            menu.addItem(item)
        }
        let isOpen = !placement.isThumbnail
        var isImage = false, isColor = false
        switch pin.artwork.content {
        case .image: isImage = true
        case .color: isColor = true
        case .text: break
        }
        add(UIStrings.text("Annotate", "标注"), "pencil.tip.crop.circle", .annotate, key: " ", isEnabled: isOpen)
        if isImage { add(UIStrings.text("Select Text", "选取文字"), "text.viewfinder", .selectText, isEnabled: isOpen) }
        if !isColor { add(UIStrings.text("Translate", "翻译"), "translate", .translate, isEnabled: isOpen) }
        menu.addItem(.separator())
        let copiesText = pin.copiesText
        add(copiesText ? UIStrings.text("Copy Text", "复制文字") : UIStrings.text("Copy", "复制"), "doc.on.doc", .copy, key: "c", keys: .command)
        if copiesText { add(UIStrings.text("Copy as Image", "复制为图片"), "photo.on.rectangle", .copyImage, key: "c", keys: [.command, .shift]) }
        add(UIStrings.text("Save As…", "另存为…"), "square.and.arrow.down", .save, key: "s", keys: .command)
        add(UIStrings.text("Quick Save", "快速保存"), "folder", .quickSave, key: "s", keys: [.command, .shift])
        menu.addItem(.separator())
        add(UIStrings.text("Actual Size", "原始大小") + "  (\(Int((placement.zoom * 100).rounded()))%)", "1.magnifyingglass", .reset, key: "0", keys: .command,
            isEnabled: isOpen && !placement.isLocked)
        let opacityItem = opacity(of: pin)
        opacityItem.isEnabled = !placement.isLocked
        menu.addItem(opacityItem)
        let canTransform = !pin.isEditing && !placement.isLocked
        add(UIStrings.text("Rotate Right", "向右旋转"), "rotate.right", .turn(1), key: "1", isEnabled: canTransform)
        add(UIStrings.text("Rotate Left", "向左旋转"), "rotate.left", .turn(-1), key: "2", isEnabled: canTransform)
        add(UIStrings.text("Flip Horizontal", "水平翻转"), "arrow.left.and.right", .flip(horizontally: true), key: "3", isEnabled: canTransform)
        add(UIStrings.text("Flip Vertical", "垂直翻转"), "arrow.up.and.down", .flip(horizontally: false), key: "4", isEnabled: canTransform)
        menu.addItem(.separator())
        add(UIStrings.text("Lock Position", "锁定位置"), "lock", .lock, key: "l", isOn: placement.isLocked, isEnabled: !pin.isEditing)
        add(UIStrings.text("Flush 1:1 Rim", "贴合比对边框"), "square.dashed", .flushRim, key: "b", isOn: placement.isFlushRim, isEnabled: !pin.isEditing)
        add(UIStrings.text("Thumbnail", "缩略图"), "rectangle.compress.vertical", .thumbnail, isOn: placement.isThumbnail, isEnabled: !placement.isLocked)
        add(UIStrings.text("Let Clicks Pass Through", "鼠标穿透"), "cursorarrow.slash", .clickThrough, isOn: placement.passesClicksThrough)
        menu.addItem(.separator())
        add(UIStrings.text("Close", "关闭"), "xmark", .close, key: "w", keys: .command)
        add(UIStrings.text("Close for Good", "彻底关闭"), "trash", .destroy, key: "\u{1b}", keys: .shift)
        return menu
    }

    private static func opacity(of pin: PinModel) -> NSMenuItem {
        let item = NSMenuItem(title: UIStrings.text("Opacity", "不透明度"), action: nil, keyEquivalent: ""), choices = NSMenu()
        item.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        for percent in [100, 75, 50, 25] {
            let choice = PinMenuAction.item("\(percent)%", nil) { [weak pin] in pin?.setOpacity(Double(percent) / 100) }
            choice.state = Int((pin.geometry.placement.opacity * 100).rounded()) == percent ? .on : .off
            choices.addItem(choice)
        }
        item.submenu = choices
        return item
    }
}
