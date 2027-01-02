import AppKit
import GlossaCore
import SwiftUI

// WHY: Every engine shows its maker's own mark and colours, so the one in use is known before its name is read.
// The marks say which service gets the text. They belong to their owners, see THIRD_PARTY_NOTICES.md.
enum EngineMark {
    private static let cache = EngineKind.allCases.reduce(into: [EngineKind: NSImage]()) { $0[$1] = make($1) }

    static func image(_ kind: EngineKind) -> NSImage { cache[kind] ?? NSImage() }

    private static func make(_ kind: EngineKind) -> NSImage? {
        switch kind {
        // WHY: This mark is black on light and white on dark.
        case .chatGPT: drawing(blossom).map { placed($0, color: .labelColor) }
        case .claudeCode: drawing(burst).map { placed($0) }
        case .gemini: drawing(spark).map { placed($0) }
        case .googleCloud: drawing(cloud).map { placed($0) }
        // WHY: Apple's logo may not stand for a service in other apps. Its symbol for translation may.
        case .apple: symbol("translate").map { placed($0, color: .systemBlue) }
        case .apiKey: symbol("key.fill").map { placed($0, color: .systemGray) }
        }
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    }

    private static func drawing(_ paths: String) -> NSImage? {
        let mark = NSImage(data: Data(#"<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">\#(paths)</svg>"#.utf8))
        mark?.size = NSSize(width: 14, height: 14)
        return mark
    }

    // WHY: One square for all, so names line up below each other in a menu. A menu also paints symbols and templates in the theme's tint,
    // which would take their own colour away. Drawn on demand, because that colour depends on the appearance of the window that shows it.
    private static func placed(_ shape: NSImage, color: NSColor? = nil) -> NSImage {
        let mark = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { area in
            let scale = min(1, area.width / shape.size.width, area.height / shape.size.height)
            let size = NSSize(width: shape.size.width * scale, height: shape.size.height * scale)
            shape.draw(in: NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height))
            if let color {
                color.setFill()
                area.fill(using: .sourceAtop)
            }
            return true
        }
        mark.cacheMode = .never
        return mark
    }

    // WHY: From @lobehub/icons-static-svg 1.107.0. Arc flags are spaced out, because macOS drops a path in which they touch the next number.
    private static let blossom = ##"<path d="M9.205 8.658v-2.26c0 -.19 .072 -.333 .238 -.428l4.543 -2.616c.619 -.357 1.356 -.523 2.117 -.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357 -.024 .547l-4.71 -2.759a.797 .797 0 0 0 -.856 0l-5.97 3.473zm10.609 8.8V12.06c0 -.333 -.143 -.57 -.429 -.737l-5.97 -3.473 1.95 -1.118a.433 .433 0 0 1 .476 0l4.543 2.617c1.309 .76 2.189 2.378 2.189 3.948 0 1.808 -1.07 3.473 -2.76 4.163zM7.802 12.703l-1.95 -1.142c-.167 -.095 -.239 -.238 -.239 -.428V5.899c0 -2.545 1.95 -4.472 4.591 -4.472 1 0 1.927 .333 2.712 .928L8.23 5.067c-.285 .166 -.428 .404 -.428 .737v6.898zM12 15.128l-2.795 -1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0 -1.927 -.332 -2.712 -.927l4.686 -2.712c.285 -.166 .428 -.404 .428 -.737v-6.898l1.974 1.142c.167 .095 .238 .238 .238 .428v5.233c0 2.545 -1.974 4.472 -4.614 4.472zm-5.637 -5.303l-4.544 -2.617c-1.308 -.761 -2.188 -2.378 -2.188 -3.948A4.482 4.482 0 0 1 4.21 6.327v5.423c0 .333 .143 .571 .428 .738l5.947 3.449 -1.95 1.118a.432 .432 0 0 1 -.476 0zm-.262 3.9c-2.688 0 -4.662 -2.021 -4.662 -4.519 0 -.19 .024 -.38 .047 -.57l4.686 2.71c.286 .167 .571 .167 .856 0l5.97 -3.448v2.26c0 .19 -.07 .333 -.237 .428l-4.543 2.616c-.619 .357 -1.356 .523 -2.117 .523zm5.899 2.83a5.947 5.947 0 0 0 5.827 -4.756C22.287 18.339 24 15.84 24 13.296c0 -1.665 -.713 -3.282 -1.998 -4.448 .119 -.5 .19 -.999 .19 -1.498 0 -3.401 -2.759 -5.947 -5.946 -5.947 -.642 0 -1.26 .095 -1.88 .31A5.962 5.962 0 0 0 10.205 0a5.947 5.947 0 0 0 -5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666 .713 3.283 1.998 4.448 -.119 .5 -.19 1 -.19 1.499 0 3.401 2.759 5.946 5.946 5.946 .642 0 1.26 -.095 1.88 -.309a5.96 5.96 0 0 0 4.162 1.713z"/>"##
    private static let burst = ##"<path d="M4.709 15.955l4.72 -2.647 .08 -.23 -.08 -.128H9.2l-.79 -.048 -2.698 -.073 -2.339 -.097 -2.266 -.122 -.571 -.121L0 11.784l.055 -.352 .48 -.321 .686 .06 1.52 .103 2.278 .158 1.652 .097 2.449 .255h.389l.055 -.157 -.134 -.098 -.103 -.097 -2.358 -1.596 -2.552 -1.688 -1.336 -.972 -.724 -.491 -.364 -.462 -.158 -1.008 .656 -.722 .881 .06 .225 .061 .893 .686 1.908 1.476 2.491 1.833 .365 .304 .145 -.103 .019 -.073 -.164 -.274 -1.355 -2.446 -1.446 -2.49 -.644 -1.032 -.17 -.619a2.97 2.97 0 0 1 -.104 -.729L6.283 .134 6.696 0l.996 .134 .42 .364 .62 1.414 1.002 2.229 1.555 3.03 .456 .898 .243 .832 .091 .255h.158V9.01l.128 -1.706 .237 -2.095 .23 -2.695 .08 -.76 .376 -.91 .747 -.492 .584 .28 .48 .685 -.067 .444 -.286 1.851 -.559 2.903 -.364 1.942h.212l.243 -.242 .985 -1.306 1.652 -2.064 .73 -.82 .85 -.904 .547 -.431h1.033l.76 1.129 -.34 1.166 -1.064 1.347 -.881 1.142 -1.264 1.7 -.79 1.36 .073 .11 .188 -.02 2.856 -.606 1.543 -.28 1.841 -.315 .833 .388 .091 .395 -.328 .807 -1.969 .486 -2.309 .462 -3.439 .813 -.042 .03 .049 .061 1.549 .146 .662 .036h1.622l3.02 .225 .79 .522 .474 .638 -.079 .485 -1.215 .62 -1.64 -.389 -3.829 -.91 -1.312 -.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33 .127 .578 -.322 .455 -.34 -.049 -2.205 -1.657 -.851 -.747 -1.926 -1.62h-.128v.17l.444 .649 2.345 3.521 .122 1.08 -.17 .353 -.608 .213 -.668 -.122 -1.374 -1.925 -1.415 -2.167 -1.143 -1.943 -.14 .08 -.674 7.254 -.316 .37 -.729 .28 -.607 -.461 -.322 -.747 .322 -1.476 .389 -1.924 .315 -1.53 .286 -1.9 .17 -.632 -.012 -.042 -.14 .018 -1.434 1.967 -2.18 2.945 -1.726 1.845 -.414 .164 -.717 -.37 .067 -.662 .401 -.589 2.388 -3.036 1.44 -1.882 .93 -1.086 -.006 -.158h-.055L4.132 18.56l-1.13 .146 -.487 -.456 .061 -.746 .231 -.243 1.908 -1.312 -.006 .006z" fill="#D97757" fill-rule="nonzero"/>"##
    private static let cloud = ##"<path d="M15.961 7.327l2.086 -2.086 .14 -.879C14.384 .905 8.34 1.297 4.913 5.18A9.643 9.643 0 0 0 2.88 8.991l.747 -.105 4.172 -.688 .322 -.33c1.856 -2.038 4.994 -2.312 7.137 -.578l.703 .037z" fill="#EA4335"/><path d="M21.02 8.93a9.399 9.399 0 0 0 -2.834 -4.568L15.258 7.29a5.204 5.204 0 0 1 1.91 4.129v.52a2.606 2.606 0 0 1 2.607 2.605c0 1.44 -1.167 2.577 -2.606 2.577h-5.22l-.512 .556v3.126l.513 .49h5.219c3.743 .03 6.802 -2.952 6.83 -6.695a6.778 6.778 0 0 0 -2.98 -5.668z" fill="#4285F4"/><path d="M6.738 21.293h5.212v-4.172H6.738c-.371 0 -.731 -.08 -1.069 -.234l-.74 .227 -2.1 2.086 -.183 .71a6.763 6.763 0 0 0 4.092 1.383z" fill="#34A853"/><path d="M6.738 7.759A6.778 6.778 0 0 0 2.646 19.91l3.023 -3.023a2.606 2.606 0 1 1 3.448 -3.448l3.023 -3.023a6.771 6.771 0 0 0 -5.402 -2.657z" fill="#FBBC05"/>"##
    private static let star = #"M20.616 10.835a14.147 14.147 0 0 1 -4.45 -3.001 14.111 14.111 0 0 1 -3.678 -6.452 .503 .503 0 0 0 -.975 0 14.134 14.134 0 0 1 -3.679 6.452 14.155 14.155 0 0 1 -4.45 3.001c-.65 .28 -1.318 .505 -2.002 .678a.502 .502 0 0 0 0 .975c.684 .172 1.35 .397 2.002 .677a14.147 14.147 0 0 1 4.45 3.001 14.112 14.112 0 0 1 3.679 6.453 .502 .502 0 0 0 .975 0c.172 -.685 .397 -1.351 .677 -2.003a14.145 14.145 0 0 1 3.001 -4.45 14.113 14.113 0 0 1 6.453 -3.678 .503 .503 0 0 0 0 -.975 13.245 13.245 0 0 1 -2.003 -.678z"#
    private static let spark = ["#3186FF", "url(#g0)", "url(#g1)", "url(#g2)"].map { #"<path d="\#(star)" fill="\#($0)"/>"# }.joined() + ##"<defs><linearGradient gradientUnits="userSpaceOnUse" id="g0" x1="7" x2="11" y1="15.5" y2="12"><stop stop-color="#08B962"/><stop offset="1" stop-color="#08B962" stop-opacity="0"/></linearGradient><linearGradient gradientUnits="userSpaceOnUse" id="g1" x1="8" x2="11.5" y1="5.5" y2="11"><stop stop-color="#F94543"/><stop offset="1" stop-color="#F94543" stop-opacity="0"/></linearGradient><linearGradient gradientUnits="userSpaceOnUse" id="g2" x1="3.5" x2="17.5" y1="13.5" y2="12"><stop stop-color="#FABC12"/><stop offset=".46" stop-color="#FABC12" stop-opacity="0"/></linearGradient></defs>"##
}

// WHY: The name stands beside it or in its label, so the mark itself stays silent.
struct EngineMarkView: View {
    let kind: EngineKind

    var body: some View {
        Image(nsImage: EngineMark.image(kind))
            .accessibilityHidden(true)
    }
}

// WHY: The mark takes the place of an icon, so the system's own check mark shows which engine is chosen.
struct EngineMenuRow: View {
    let kind: EngineKind
    let title: String
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isSelected }, set: { _ in choose() })) {
            EngineLabel(kind: kind, title: title)
        }
    }
}

struct EngineLabel: View {
    let kind: EngineKind
    var title: String?

    var body: some View {
        Label { Text(title ?? UIStrings.Engines.name(kind)) } icon: { Image(nsImage: EngineMark.image(kind)) }
            .labelStyle(.titleAndIcon)
    }
}
