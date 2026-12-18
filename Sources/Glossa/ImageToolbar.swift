import AppKit
import GlossaCore
import SwiftUI

enum ImageViewMode: String, CaseIterable {
    case compare, translated, text

    var title: String {
        switch self {
        case .compare: UIStrings.text("Compare", "双图对照")
        case .translated: UIStrings.text("Translation", "译图")
        case .text: UIStrings.text("Text", "文字")
        }
    }
}

private extension NSToolbarItem.Identifier {
    static let capture = Self("capture")
    static let pasteImage = Self("pasteImage")
    static let viewMode = Self("viewMode")
    static let zoomOut = Self("zoomOut")
    static let zoomIn = Self("zoomIn")
    static let fit = Self("fit")
    static let saveImage = Self("saveImage")
}

private struct ImageModePicker: View {
    let document: ImageTranslation
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hover: ImageViewMode?

    private func title(_ mode: ImageViewMode) -> String {
        if document.selectingText && mode == .compare { return UIStrings.text("Image", "原图") }
        return mode.title
    }

    var body: some View {
        // WHY: Unified toolbars already supply the material and stroke. Moving the image would also move selection targets.
        let selection = document.viewMode
        let modes = document.availableViews
        let index = modes.firstIndex(of: selection) ?? 0
        let width: CGFloat = UIStrings.chinese ? 68 : 88
        HStack(spacing: 0) {
            ForEach(modes, id: \.self) { mode in
                let selected = mode == selection
                Button { document.setViewMode(mode) } label: {
                    Text(title(mode))
                        .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1)
                        .frame(width: width, height: 22)
                        .background {
                            Capsule().fill(hover == mode && !selected ? Theme.hover : .clear)
                                .animation(reducedMotion ? nil : Theme.Motion.touch, value: hover)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(title(mode) + "  ⌘" + String((modes.firstIndex(of: mode) ?? 0) + 1))
                .onHover { over in
                    if over { hover = mode } else if hover == mode { hover = nil }
                }
            }
        }
        .overlay {
            // WHY: Clip the light glyphs with the moving fill so labels never flash white on ivory.
            HStack(spacing: 0) {
                ForEach(modes, id: \.self) { mode in
                    Text(title(mode))
                        .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                        .lineLimit(1)
                        .frame(width: width, height: 22)
                }
            }
            .foregroundStyle(Theme.primaryForeground)
            .background(Theme.primary)
            .mask(alignment: .leading) {
                Capsule()
                    .frame(width: width, height: 22)
                    .offset(x: CGFloat(index) * width)
                    .animation(reducedMotion ? nil : Theme.Motion.selection, value: selection)
            }
            .overlay(alignment: .leading) {
                if contrast == .increased {
                    Capsule().strokeBorder(Theme.foreground)
                        .frame(width: width, height: 22)
                        .offset(x: CGFloat(index) * width)
                        .animation(reducedMotion ? nil : Theme.Motion.selection, value: selection)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .offset(y: 1)
        .padding(.horizontal, 3)
        .frame(height: 26)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Image View", "图片视图"))
        .accessibilityValue(title(selection))
    }
}

@MainActor
final class ImageToolbar: NSObject, NSToolbarDelegate, NSToolbarItemValidation {
    private weak var host: ImageWindowController?
    private let control: NSHostingView<ImageModePicker>
    private let toolbar = NSToolbar(identifier: "ImageTranslate")
    private let fitButton = NSButton()

    init(host: ImageWindowController) {
        self.host = host
        control = NSHostingView(rootView: ImageModePicker(document: host.translation))
        super.init()
        fitButton.title = "100%"
        fitButton.font = .monospacedDigitSystemFont(ofSize: Theme.FontSize.sm, weight: .medium)
        fitButton.isBordered = false
        fitButton.target = self
        fitButton.action = #selector(fitImage)
        fitButton.widthAnchor.constraint(equalToConstant: 50).isActive = true
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.viewMode]
        host.window?.titleVisibility = .hidden
        host.window?.toolbarStyle = .unifiedCompact
        host.window?.toolbar = toolbar
        refresh()
    }

    func refresh() {
        guard let doc = host?.translation else { return }
        doc.zoomChanged = { [weak self, weak doc] percent in
            guard let self, let doc, host?.translation === doc else { return }
            fitButton.title = String(percent) + "%"
        }
        if control.rootView.document !== doc { control.rootView = ImageModePicker(document: doc) }
        for item in toolbar.items { describe(item) }
        toolbar.validateVisibleItems()
    }

    @objc private func fitImage() { host?.translation.zoom(.fit) }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.capture, .pasteImage, .flexibleSpace, .viewMode, .flexibleSpace, .zoomOut, .fit, .zoomIn, .space, .saveImage]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id == .viewMode {
            item.view = control
            item.visibilityPriority = .high
        } else if id == .fit {
            item.view = fitButton
            item.target = self
            item.action = #selector(fitImage)
        } else {
            item.target = self
            item.action = #selector(performAction(_:))
        }
        describe(item)
        return item
    }

    private func describe(_ item: NSToolbarItem) {
        let selecting = host?.translation.selectingText == true
        let label: String
        let icon: String
        switch item.itemIdentifier {
        case .capture: (label, icon) = selecting ? (UIStrings.Menu.selectImageText, "text.viewfinder") : (UIStrings.Menu.translateImage, "viewfinder")
        case .pasteImage: (label, icon) = (selecting ? UIStrings.Menu.selectClipboardText : UIStrings.Menu.translateClipboardImage, "clipboard")
        case .zoomOut: (label, icon) = (UIStrings.Image.zoomOut, "minus.magnifyingglass")
        case .zoomIn: (label, icon) = (UIStrings.Image.zoomIn, "plus.magnifyingglass")
        case .fit:
            item.label = UIStrings.Image.fit
            fitButton.toolTip = UIStrings.Image.fit + "  ⌘0"
            fitButton.setAccessibilityLabel(UIStrings.Image.fit)
            return
        case .saveImage: (label, icon) = selecting ? (UIStrings.text("Copy Image", "复制原图"), "photo.on.rectangle") : (UIStrings.Image.saveImage, "square.and.arrow.down")
        case .viewMode: item.label = UIStrings.text("View", "视图"); return
        default: return
        }
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
    }

    @objc private func performAction(_ item: NSToolbarItem) {
        guard let host else { return }
        switch item.itemIdentifier {
        case .capture: host.captureAgain()
        case .pasteImage: host.paste(nil)
        case .zoomOut: host.translation.zoom(.smaller)
        case .zoomIn: host.translation.zoom(.larger)
        case .saveImage:
            if host.translation.selectingText { host.translation.copyImage(.original) }
            else { host.saveImage() }
        default: break
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let host else { return false }
        switch item.itemIdentifier {
        case .saveImage: return host.translation.selectingText ? host.translation.copyState != .writing(.original) : host.translation.canSave
        case .zoomIn, .zoomOut, .fit: return host.translation.viewMode != .text
        default: return true
        }
    }
}
