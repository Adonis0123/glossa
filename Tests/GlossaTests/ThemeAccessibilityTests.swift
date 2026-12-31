import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import ImageIO
import SwiftUI
import Testing
@testable import Glossa

@MainActor
@Suite struct ThemeAccessibilityTests {
    private static let normal = Theme.Accessibility()
    private static let contrast = Theme.Accessibility(increasesContrast: true)
    private static let opaque = Theme.Accessibility(reducesTransparency: true)

    private func luminance(_ color: NSColor) throws -> CGFloat {
        let color = try #require(color.usingColorSpace(.sRGB))
        func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    private func ratio(_ a: NSColor, _ b: NSColor) throws -> CGFloat {
        let (a, b) = (try luminance(a), try luminance(b))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // WHY: Contrast has to be measured on what reaches the screen, so translucent colours are blended in sRGB the way the window server does it.
    private func over(_ top: NSColor, _ bottom: NSColor) throws -> NSColor {
        let (top, bottom) = (try #require(top.usingColorSpace(.sRGB)), try #require(bottom.usingColorSpace(.sRGB)))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a * top.alphaComponent + b * (1 - top.alphaComponent) }
        return NSColor(srgbRed: mix(top.redComponent, bottom.redComponent), green: mix(top.greenComponent, bottom.greenComponent),
                       blue: mix(top.blueComponent, bottom.blueComponent), alpha: 1)
    }

    private func lightness(_ color: NSColor) throws -> CGFloat { 116 * cbrt(try luminance(color)) - 16 }

    private func chromaSpread(_ color: NSColor) throws -> CGFloat {
        let color = try #require(color.usingColorSpace(.sRGB)), parts = [color.redComponent, color.greenComponent, color.blueComponent]
        return try #require(parts.max()) - #require(parts.min())
    }

    @Test func surfacesTurnOpaqueWhenTransparencyIsReduced() throws {
        let hud = Theme.HUD.surfaceToken
        #expect(hud.light == .init(hex: 0xFFFFFF, alpha: 0.94) && hud.dark == .init(hex: 0x1A1A1A, alpha: 0.90))
        #expect(hud.highContrastLight == .init(hex: 0xFFFFFF) && hud.highContrastDark == .init(hex: 0x0E0E0E))
        for dark in [false, true] {
            for color in [Theme.HUD.nsSurface, Theme.HUD.nsSubBarSurface, Theme.HUD.nsBadgeFill,
                          Theme.HUD.Tooltip.nsSurface, Theme.Overlay.pillFill, Theme.Overlay.lightFill] {
                #expect(try #require(Theme.resolved(color, for: Self.normal, dark: dark)).alphaComponent < 1)
                #expect(try #require(Theme.resolved(color, for: Self.opaque, dark: dark)).alphaComponent == 1)
                #expect(try #require(Theme.resolved(color, for: Self.contrast, dark: dark)).alphaComponent == 1)
            }
            #expect(Theme.resolved(Theme.HUD.nsSurfaceOpaque, for: Self.normal, dark: dark)?.alphaComponent == 1)
        }
        #expect(Theme.Pin.outerRimToken.resolved(for: Self.opaque).alphaComponent == Theme.Pin.outerRimToken.resolved(for: Self.normal).alphaComponent)
    }

    @Test func frostedInkStaysReadableOverAnyBackdrop() throws {
        let saved = Theme.current; defer { Theme.current = saved }
        #expect(Set(ColorTheme.allCases.map { Theme.HUD.selectedSurfaceToken(for: $0).highContrastDark.hex }).count == ColorTheme.allCases.count)
        for (mode, dark, primary, active) in [(Self.normal, false, 10.0, 5.5), (Self.normal, true, 9.0, 5.0),
                                              (Self.contrast, false, 10.0, 7.0), (Self.contrast, true, 10.0, 7.0)] {
            func color(_ color: NSColor) throws -> NSColor { try #require(Theme.resolved(color, for: mode, dark: dark)) }
            let ink = try color(Theme.HUD.nsForeground)
            for backdrop in [NSColor.black, .white] {
                let surface = try over(color(Theme.HUD.nsSurface), backdrop), place: Comment = "dark=\(dark) \(mode) over \(backdrop)"
                #expect(try ratio(ink, surface) >= primary, place)
                #expect(try ratio(color(Theme.HUD.nsSecondary), surface) >= 5.5, place)
                #expect(try ratio(color(Theme.HUD.nsMuted), surface) >= 4.5, place)
                for theme in ColorTheme.allCases {
                    Theme.current = theme
                    let activeFill = try over(color(Theme.HUD.nsSelectedSurface), surface)
                    #expect(try ratio(color(Theme.HUD.nsSelectedForeground), activeFill) >= active, "\(theme) \(place)")
                }
                for cell in [Theme.HUD.nsHover, Theme.HUD.nsPressed] {
                    #expect(try ratio(ink, over(color(cell), surface)) >= 4.5, place)
                }
                let tipSurface = try over(color(Theme.HUD.Tooltip.nsSurface), backdrop)
                #expect(try ratio(color(Theme.HUD.Tooltip.nsLabel), tipSurface) >= 12.0, place)
                let minCap: CGFloat = dark ? 7.2 : 7.0
                #expect(try ratio(color(Theme.HUD.Tooltip.nsKeycapGlyph), color(Theme.HUD.Tooltip.nsKeycapFill)) >= minCap, place)
            }
        }
    }

    @Test func scrimLeavesWhitePaperAiry() throws {
        func scrim(_ mode: Theme.Accessibility, dark: Bool) throws -> (alpha: CGFloat, paper: CGFloat) {
            let dim = try #require(Theme.resolved(Theme.Overlay.dim, for: mode, dark: dark))
            return (dim.alphaComponent, try lightness(over(dim, .white)))
        }
        // WHY: Constant ~15-16% scrim keeps white windows airy (>84 L*) in both Light and Dark OS appearances.
        let cement = try lightness(over(.black.withAlphaComponent(0.40), .white))
        #expect(abs(cement - 63.2) < 0.1)
        let light = try scrim(Self.normal, dark: false), dark = try scrim(Self.normal, dark: true)
        #expect(light.paper > 85 && dark.paper > 84 && light.paper > cement && dark.paper > cement)
        #expect(abs(light.alpha - 0.15) < 0.01 && abs(dark.alpha - 0.16) < 0.01)
        #expect(try scrim(Self.contrast, dark: false).alpha > light.alpha && scrim(Self.contrast, dark: true).alpha > dark.alpha)
    }

    @Test func confirmKeycapIsAnodizedThemeAccentAndReadable() throws {
        let saved = Theme.current; defer { Theme.current = saved }
        let style = HUDButtonStyle(prominent: true)
        #expect(style.role == .primaryKeycap && style.radius == 16 && HUDButtonStyle.primaryKeycapWidth == 38 && HUDButtonStyle.primaryKeycapSize == 32 && Theme.PopoverChrome.ctaRadius == 11 && Theme.PopoverChrome.secondaryRadius == 10)
        for theme in ColorTheme.allCases {
            Theme.current = theme
            for (mode, dark) in [(Self.normal, false), (Self.normal, true), (Self.contrast, false), (Self.contrast, true)] {
                let copiedGlyph = try #require(Theme.resolved(Theme.copiedButtonForeground, for: mode, dark: dark))
                #expect(try luminance(copiedGlyph) > 0.99 && ratio(copiedGlyph, Theme.copiedButtonTopToken.resolved(for: mode, dark: dark)) >= 4.5 && ratio(copiedGlyph, Theme.copiedButtonBottomToken.resolved(for: mode, dark: dark)) >= 4.5)
                let keycapGlyph = Theme.HUD.Keycap.foregroundToken(for: theme).resolved(for: mode, dark: dark)
                let ctaGlyph = try #require(Theme.resolved(Theme.primaryForeground, for: mode, dark: dark))
                for state in Theme.HUD.Keycap.Interaction.allCases {
                    let stops = Theme.HUD.Keycap.stops(for: state, theme: theme), mid = Theme.HUD.Keycap.midColor(for: state, theme: theme, accessibility: mode, dark: dark)
                    let top = stops.top.resolved(for: mode, dark: dark), bottom = stops.bottom.resolved(for: mode, dark: dark)
                    let worstContrast = try min(ratio(keycapGlyph, top), min(ratio(keycapGlyph, mid), ratio(keycapGlyph, bottom)))
                    let chroma = try chromaSpread(bottom), minKeycap: CGFloat = (theme == .green && !mode.increasesContrast) ? 3.0 : 4.5
                    #expect(top == bottom && worstContrast >= minKeycap && (theme == .neutral ? chroma < 0.01 : chroma > 0.25), "\(theme) keycap dark=\(dark) \(mode) \(state): \(worstContrast)")
                    let ctaStops = Theme.primaryButtonStops(for: state, theme: theme)
                    #expect(try ctaStops.top == ctaStops.bottom && min(ratio(ctaGlyph, ctaStops.top.resolved(for: mode, dark: dark)), ratio(ctaGlyph, ctaStops.bottom.resolved(for: mode, dark: dark))) >= 4.5)
                }
            }
        }
    }

    @Test func capsuleEndsDrawInsideBoundsWithZeroDetachedPixels() throws {
        func verifyDecodedPNG(_ view: NSView, label: String) throws {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let bitmap = try #require(PixelBitmap(cgImage))
            var minX = bitmap.width, maxX = -1
            for y in 0..<bitmap.height {
                var spans = 0, inside = false
                for x in 0..<bitmap.width {
                    let alpha = bitmap.bytes[(y * bitmap.width + x) * 4 + 3]
                    if alpha > 0 {
                        if !inside { spans += 1; inside = true }
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                    } else {
                        inside = false
                    }
                }
                // WHY: A detached 1px vertical outer-keyline slice creates two non-zero horizontal spans on a scanline.
                #expect(spans <= 1, "\(label) row \(y) has detached vertical pixel span (\(spans))")
            }
            #expect(minX <= 2 && maxX >= bitmap.width - 3, "\(label) bounds alignment minX=\(minX) maxX=\(maxX)")
            // WHY: Rounded capsule ends must be transparent in corner rows of the outermost touched columns, never a clipped vertical wall.
            for cornerY in [0, 1, bitmap.height - 2, bitmap.height - 1] {
                #expect(bitmap.bytes[(cornerY * bitmap.width + minX) * 4 + 3] == 0, "\(label) left corner (\(minX), \(cornerY)) clipped")
                #expect(bitmap.bytes[(cornerY * bitmap.width + maxX) * 4 + 3] == 0, "\(label) right corner (\(maxX), \(cornerY)) clipped")
            }
        }

        let coordinator = SelectionFloatCoordinator()
        defer { coordinator.stop() }
        coordinator.showPreview(at: CGPoint(x: 320, y: 240))
        let floatWindow = try #require(NSApp.windows.first { $0 is SelectionFloatWindow })

        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let sample = try StubImages.sample(size: CGSize(width: 200, height: 120))
        let services = SnipServices(
            detector: DetectionLane.makeDetector(),
            text: TextLane.makeText(reader: CountedImageReader([])) { _, _ in fatalError() },
            renderer: Canvas.renderer,
            makeEditor: { _, _, _ in fatalError() },
            exporter: SnipExporter(clipboard: ImageClipboard(board), pasteboard: board, folder: { .temporaryDirectory }) { _, _, _ in },
            pasteboard: board,
            preferences: { CapturePreferences() },
            translateText: { _, _ in }
        )
        let pin = PinModel(PinnedItem(content: .image(sample), document: AnnotationDocument(viewport: CGRect(x: 0, y: 0, width: 200, height: 120)),
                                      placement: .init(center: CGPoint(x: 300, y: 300))), services: services)
        pin.preview(.reading(isSlow: true))
        let anchorWindow = NSWindow(contentRect: CGRect(x: 200, y: 240, width: 200, height: 120), styleMask: .borderless, backing: .buffered, defer: true)
        anchorWindow.isReleasedWhenClosed = false
        let pinBar = PinBarPanel(pin: pin, role: .tools)
        defer { pinBar.leave(); anchorWindow.close() }
        #expect(pinBar.stage(below: anchorWindow))

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = NSAppearance(named: name)
            floatWindow.appearance = appearance
            pinBar.appearance = appearance
            try verifyDecodedPNG(#require(floatWindow.contentView), label: "selectionFloat-\(name.rawValue)")
            try verifyDecodedPNG(#require(pinBar.contentView), label: "pinReading-\(name.rawValue)")
        }
    }

    @Test func rimsStrengthenUnderHighContrast() throws {
        for token in [Theme.HUD.outerKeylineToken, Theme.Pin.outerRimToken, Theme.Pin.flushRimToken] {
            #expect(token.resolved(for: Self.contrast).alphaComponent > token.resolved(for: Self.normal).alphaComponent)
        }
        #expect(try luminance(Theme.Pin.outerRimToken.resolved(for: Self.contrast, dark: true)) > 0.99)
        #expect(try luminance(Theme.Pin.outerRimToken.resolved(for: Self.normal, dark: true)) < 0.01)
        // WHY: AppKit hands out the plain appearance while the system setting is off, so the drawn colour is compared with this Mac's own setting.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            var drawn: NSColor?
            appearance.performAsCurrentDrawingAppearance { drawn = Theme.HUD.nsSurface.usingColorSpace(.sRGB) }
            let expected = Theme.HUD.surfaceToken.resolved(for: .current(for: appearance), dark: name == .darkAqua)
            #expect(try ratio(#require(drawn), expected) < 1.01 && drawn?.alphaComponent == expected.alphaComponent)
        }
    }

    @Test(arguments: ColorTheme.allCases) func selectedButtonRimMeetsContrastWhenDifferentiatingWithoutColor(theme: ColorTheme) throws {
        let saved = Theme.current; defer { Theme.current = saved }; Theme.current = theme
        let canvasSize = CGFloat(64), buttonSize = CGFloat(36)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let dark = name == .darkAqua
            let appearance = try #require(NSAppearance(named: name))
            window.appearance = appearance
            let root = ZStack {
                Color(nsColor: Theme.HUD.nsSurfaceOpaque)
                Button(action: {}) {
                    Image(systemName: "square")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: buttonSize, height: buttonSize)
                }
                .buttonStyle(HUDButtonStyle(selected: true))
            }
            .frame(width: canvasSize, height: canvasSize)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\._accessibilityDifferentiateWithoutColor, true)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = appearance
            hosting.frame = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let bitmap = try #require(rep.cgImage.flatMap(PixelBitmap.init))
            let scaleX = CGFloat(bitmap.width) / canvasSize, scaleY = CGFloat(bitmap.height) / canvasSize
            let tray = bitmap.color(x: Int((4 * scaleX).rounded()), y: Int((4 * scaleY).rounded()))
            let midX = bitmap.width / 2, midY = bitmap.height / 2
            let edgeLowX = Int((12 * scaleX).rounded())...Int((17 * scaleX).rounded())
            let edgeHighX = Int((47 * scaleX).rounded())...Int((52 * scaleX).rounded())
            let edgeLowY = Int((12 * scaleY).rounded())...Int((17 * scaleY).rounded())
            let edgeHighY = Int((47 * scaleY).rounded())...Int((52 * scaleY).rounded())
            var peakRimVsTray = 0.0
            for x in Array(edgeLowX) + Array(edgeHighX) {
                peakRimVsTray = max(peakRimVsTray, bitmap.color(x: x, y: midY).contrast(with: tray))
            }
            for y in Array(edgeLowY) + Array(edgeHighY) {
                peakRimVsTray = max(peakRimVsTray, bitmap.color(x: midX, y: y).contrast(with: tray))
            }
            // WHY: Differentiate-without-color with Increase Contrast OFF still requires a >= 3:1 state rim against the HUD tray.
            #expect(peakRimVsTray >= 3.0, "\(theme) \(name.rawValue) peak rim vs tray contrast: \(peakRimVsTray)")
        }
    }

    @Test(arguments: [CGFloat(1), 2, 3]) func copiedPNGKeepsItsSizeInPoints(scale: CGFloat) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let context = try #require(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        await ImageClipboard(board).copy(image, scale: scale) { #expect($0 == .copied) }.value
        let copied = try #require(board.data(forType: .png)), saved = try await ImageClipboard.png(image, scale: scale)
        for data in [copied, saved] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
                #expect(abs(try #require(info[key] as? Double) - 72 * scale) < 0.05)
            }
            #expect(info[kCGImagePropertyPixelWidth] as? Int == 120 && info[kCGImagePropertyPixelHeight] as? Int == 60)
        }
        let pasted = try #require(board.readObjects(forClasses: [NSImage.self])?.first as? NSImage)
        #expect(abs(pasted.size.width - 120 / scale) < 0.05 && abs(pasted.size.height - 60 / scale) < 0.05)
    }

    // WHY: The exporter only sees pixels, so the scale has to travel from the frozen display to every way out.
    @Test(arguments: [CGFloat(1), 2]) func aSnipLeavesWithTheDensityOfItsDisplay(scale: CGFloat) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let area = CGRect(origin: .zero, size: StubImages.size)
        let image = try StubImages.sample(size: CGSize(width: area.width * scale, height: area.height * scale))
        try #require(image.width == Int(area.width * scale))
        let fixture = try SnipCoordinatorTests.Fixture(snapshot: ScreenSnapshot(displayID: 1, frame: area, image: image))
        fixture.store.settings.capture.saveFolder = folder.path
        try await fixture.finish(.copy)
        await waitUntil { fixture.messages.count == 1 }
        try await fixture.finish(.quickSave)
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        for data in [try #require(fixture.board.data(forType: .png)), try Data(contentsOf: file)] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(abs(try #require(info[kCGImagePropertyDPIWidth] as? Double) - 72 * scale) < 0.05)
            let size = try #require(NSImage(data: data)).size
            #expect(abs(size.width - 40) < 0.05 && abs(size.height - 30) < 0.05)
        }
    }

    @Test func aNewerCopySurvivesAScaledOne() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ImageClipboard(board), claim = clipboard.claim()
        board.clearContents()
        board.setString("newer", forType: .string)
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        await clipboard.copy(try #require(context.makeImage()), claim: claim, scale: 2) { #expect($0 == .superseded) }.value
        #expect(board.string(forType: .string) == "newer" && board.data(forType: .png) == nil)
    }
}
