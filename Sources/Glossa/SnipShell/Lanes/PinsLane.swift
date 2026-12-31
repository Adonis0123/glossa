import AppKit

@MainActor
enum PinsLane {
    static func makeBoard(_ services: SnipServices) -> any PinBoarding {
        let toast = CopyToast()
        weak var board: PinBoard?
        let made = PinBoard(services, environment: .init(
            makeSurface: { pin in PinPanel(pin: pin) { [weak pin] in if let pin { board?.raise(pin) } } },
            screens: { PinScreen.current() },
            warn: { title, detail, point in
                toast.show(title, detail, succeeded: false, at: PopoverPlacement.appKitPoint(fromTopLeft: point, mainScreenHeight: PinScreen.mainHeight))
            }
        ))
        board = made
        return made
    }
}
