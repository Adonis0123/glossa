import AppKit
import GlossaCore

@MainActor
enum OverlayLane {
    static func makeOverlay(_ services: SnipServices) -> any SnipOverlayPresenting { OverlayPresenter(services: services) }
}
