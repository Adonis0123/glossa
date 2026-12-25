import AppKit
import Observation
import SwiftUI

// WHY: SwiftUI's `@Environment(\.openURL)` completion runs on LaunchServices' background queue and traps Swift 6 `@MainActor` views.
@MainActor
@Observable
final class ExternalLinkOpener {
    typealias Open = @Sendable (URL) async -> Bool

    @ObservationIgnored private let openURL: Open
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var openingAddress: String?
    private(set) var failedAddress: String?

    var isOpening: Bool { openingAddress != nil }

    init(openURL: @escaping Open = ExternalLinkOpener.openInBrowser) {
        self.openURL = openURL
    }

    @discardableResult
    func open(_ address: String) -> Task<Void, Never>? {
        guard openingAddress == nil else { return nil }
        guard let url = Self.webURL(from: address) else {
            failedAddress = address
            return nil
        }
        failedAddress = nil
        openingAddress = address
        let opener = openURL
        let task = Task { [weak self] in
            let opened = await opener(url)
            guard let self, !Task.isCancelled else { return }
            self.openingAddress = nil
            self.task = nil
            if !opened { self.failedAddress = address }
        }
        self.task = task
        return task
    }

    func cancel() {
        task?.cancel()
        task = nil
        openingAddress = nil
    }

    nonisolated static func webURL(from address: String) -> URL? {
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    nonisolated static func openInBrowser(_ url: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        do {
            _ = try await NSWorkspace.shared.open(url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }
}
