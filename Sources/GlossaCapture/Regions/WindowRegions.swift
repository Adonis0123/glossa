import AppKit
import Foundation
import GlossaCore

package actor WindowRegions {
    typealias Lookup = @Sendable (pid_t, CGPoint, ContinuousClock.Instant) -> [CGRect]
    private let lookup: Lookup
    private let timeout: Duration

    package init() {
        lookup = RegionAccessibility.frames
        timeout = .seconds(Double(AX.messagingTimeout))
    }

    init(timeout: Duration = .seconds(Double(AX.messagingTimeout)), lookup: @escaping Lookup) {
        self.lookup = lookup
        self.timeout = timeout
    }

    package func regions(showing visible: Set<CGWindowID>) async -> RegionIndex {
        guard !Task.isCancelled else { return RegionIndex() }
        previous = nil
        resolve([])
        let menus = await ContentWindows.menuFrames
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        return Self.index(windows as? [[String: Any]] ?? [], displays: ScreenCapturer.displayBounds(),
                          ownPID: ProcessInfo.processInfo.processIdentifier, dockPID: dock, showing: visible, menus: menus)
    }

    static func index(_ windows: [[String: Any]], displays: [CGRect], ownPID: pid_t, dockPID: pid_t? = nil, showing visible: Set<CGWindowID>,
                      menus: [CGWindowID: CGRect] = [:]) -> RegionIndex {
        // WHY: Floating palettes and modal dialogs obscure normal windows too. Quartz already supplies their stacking order.
        let levels = Int(CGWindowLevelForKey(.normalWindow))..<Int(CGWindowLevelForKey(.dockWindow))
        // WHY: An app can keep a window out of every screenshot. The picture shows what lies behind it, so it can neither be chosen nor hide anything.
        let pictured = windows.filter { ($0[kCGWindowSharingState as String] as? NSNumber)?.uint32Value != CGWindowSharingType.none.rawValue }
        let found = pictured.compactMap { info -> DetectedRegion? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
                  info[kCGWindowIsOnscreen as String] as? Bool != false,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  // WHY: The lookup popover floats above the Dock's level. Glossa's own windows count only when the picture shows them.
                  pid == ownPID ? visible.contains(id) : levels.contains(layer),
                  let alpha = info[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0, alpha.doubleValue <= 1,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let listed = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  case let frame = pid == ownPID ? menus[id] ?? listed : listed, frame.isUsable else { return nil }
            return DetectedRegion(kind: .window, frame: frame, windowID: id, ownerPID: pid)
        }
        let overlays = pictured.compactMap { info -> CGRect? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= levels.upperBound,
                  info[kCGWindowIsOnscreen as String] as? Bool != false,
                  let alpha = info[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.isUsable,
                  // WHY: The Dock keeps a clear window over a whole display. Any other panel that large may be opaque, and the list does not say.
                  !(pid == dockPID && layer == levels.upperBound && displays.contains { frame.contains($0) }) else { return nil }
            return frame
        }
        return RegionIndex(windows: found, displays: displays.map { DetectedRegion(kind: .display, frame: $0) }, overlays: overlays)
    }

    // WHY: The app answers from its windows of this moment. If the captured one closed or moved back, a window of the same size behind it
    // would answer instead, with names the picture never showed.
    static func standing(of window: DetectedRegion, at point: CGPoint, in windows: [[String: Any]]) -> (isInFront: Bool, hasTwin: Bool) {
        // WHY: Every level counts, and windows kept out of screenshots too. The app would answer from any of them.
        let same = windows.compactMap { info -> (id: CGWindowID, frame: CGRect)? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == window.ownerPID, let id = info[kCGWindowNumber as String] as? CGWindowID,
                  info[kCGWindowIsOnscreen as String] as? Bool != false, (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.contains(point) else { return nil }
            return (id, frame)
        }
        return (same.first.map { $0.id == window.windowID && $0.frame == window.frame } ?? false, same.dropFirst().contains { $0.frame.isClose(to: window.frame) })
    }

    // WHY: The picture is frozen, but the app goes on. Only if the screen still looks the same there does the name belong to what the picture shows.
    package nonisolated func stillShows(_ picture: CGImage, at frame: CGRect) async -> Bool {
        for attempt in 0..<3 {
            // WHY: A caret blinks. Asked again a moment later, a field that did not change matches.
            if attempt > 0 { do { try await Task.sleep(for: .milliseconds(350)) } catch { return false } }
            if let now = try? await ScreenCapturer().capture(rect: frame), PictureMatch.isSame(picture, now) { return true }
        }
        return false
    }

    private static func standing(of window: DetectedRegion, at point: CGPoint) -> (isInFront: Bool, hasTwin: Bool) {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return standing(of: window, at: point, in: windows as? [[String: Any]] ?? [])
    }

    private struct Hover: Equatable {
        let point: CGPoint
        let window: DetectedRegion

        func isNear(_ other: Hover) -> Bool {
            window == other.window && hypot(point.x - other.point.x, point.y - other.point.y) < 1.5
        }
    }

    private struct Request {
        let id = UUID()
        let hover: Hover
        let deadline: ContinuousClock.Instant
        var replies: [UUID: CheckedContinuation<[DetectedRegion], Never>] = [:]
        var timer: Task<Void, Never>?
    }

    // WHY: AX cannot interrupt an IPC already in flight. Moving to a different app supersedes its answer, not its execution.
    private var latest: Request?
    private var activeID: UUID?
    private var previous: (hover: Hover, controls: [DetectedRegion])?
    private var running = false
    private var nextStart = ContinuousClock.now
    static let interval: Duration = .milliseconds(20)

    // WHY: Apart from the hover queue, so a number is never answered by, or dropped for, the next pointer position.
    package nonisolated func subject(at point: CGPoint, in window: DetectedRegion) async -> NamedElement? {
        guard window.kind == .window, let pid = window.ownerPID, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              Permissions.isGranted(.accessibility) else { return nil }
        AccessibilityEnabler.enable(pid: pid)
        // WHY: Electron builds its tree only after the first request, which can take two seconds. An app asked before gets one question.
        let wait = AccessibilityEnabler.treeWait(pid: pid), limit = ContinuousClock.now + (wait > .seconds(1) ? wait : .zero)
        while !Task.isCancelled {
            let deadline = limit > .now ? min(limit, .now + .milliseconds(500)) : .now + .milliseconds(500)
            let found = await withCheckedContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async {
                    let isThere = Self.standing(of: window, at: point).isInFront
                    reply.resume(returning: isThere ? RegionAccessibility.subject(pid, at: point, in: window.frame, until: deadline) : nil)
                }
            }
            // WHY: The picture is frozen but the app is not. A control that reaches out of its window there is not the one in the picture.
            if let found, found.frame.isUsable, found.frame.contains(point), window.frame.insetBy(dx: -1, dy: -1).contains(found.frame) {
                let now = Self.standing(of: window, at: point)
                guard now.isInFront, now.hasTwin else { return now.isInFront ? found : nil }
                // WHY: A closing window leaves the app first and the screen a moment later. Until then its twin may already have answered.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return nil }
                return Self.standing(of: window, at: point).isInFront ? found : nil
            }
            guard .now + .milliseconds(400) < limit else { return nil }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return nil }
        }
        return nil
    }

    package func elements(at point: CGPoint, in window: DetectedRegion) async -> [DetectedRegion] {
        await elements(at: point, in: window, windowOnly: false)
    }

    package func elements(at point: CGPoint, in window: DetectedRegion, windowOnly: Bool) async -> [DetectedRegion] {
        guard !Task.isCancelled else { return [] }
        guard !windowOnly, window.kind == .window, let pid = window.ownerPID, pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier, let id = window.windowID, id != kCGNullWindowID,
              window.frame.isUsable, window.frame.contains(point) else {
            previous = nil
            resolve([])
            return []
        }
        let hover = Hover(point: point, window: window)
        // WHY: Compare with the actual AX hit, never the previous mouse event. Slow movement must still cross the threshold.
        // WHY: An old answer says nothing about the other side of an edge, so it only holds inside the control it named.
        if let previous, previous.hover.isNear(hover), previous.controls.first?.frame.surrounds(point) == true {
            resolve([])
            return previous.controls.filter { $0.frame.contains(point) }
        }
        if previous?.hover.window != window { previous = nil }
        let caller = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                if latest?.hover != hover {
                    resolve([])
                    let request = Request(hover: hover, deadline: .now + timeout)
                    latest = request
                    latest?.timer = Task {
                        do { try await Task.sleep(until: request.deadline, clock: .continuous) } catch { return }
                        if latest?.id == request.id { resolve(previous?.controls ?? []) }
                    }
                }
                latest?.replies[caller] = reply
                if !running {
                    running = true
                    Task { await drain() }
                }
            }
        } onCancel: {
            Task { await self.cancel(caller) }
        }
        return Task.isCancelled ? [] : result.filter { $0.frame.contains(point) }
    }

    private func cancel(_ caller: UUID) {
        latest?.replies.removeValue(forKey: caller)?.resume(returning: [])
        if latest?.replies.isEmpty == true, latest?.id != activeID { resolve([]) }
    }

    private func drain() async {
        defer { running = false }
        while latest != nil {
            // WHY: The first point starts immediately. Later points replace the waiting request without restarting the clock.
            if nextStart > .now { try? await Task.sleep(until: nextStart, clock: .continuous) }
            guard let request = latest, let pid = request.hover.window.ownerPID else { return }
            let point = request.hover.point, deadline = request.deadline
            activeID = request.id
            let (start, frames) = await withCheckedContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async { [lookup] in
                    let now = ContinuousClock.now
                    reply.resume(returning: (now, now < deadline ? lookup(pid, point, deadline) : []))
                }
            }
            activeID = nil
            nextStart = start + Self.interval
            guard latest?.id == request.id else { continue }
            guard latest?.replies.isEmpty == false else { resolve([]); continue }
            guard ContinuousClock.now < deadline else { resolve(previous?.controls ?? []); continue }
            let window = request.hover.window
            var controls: [DetectedRegion] = []
            for frame in frames where frame.isUsable {
                let clipped = frame.intersection(window.frame)
                guard clipped.contains(point), clipped != window.frame else { continue }
                if let last = controls.last, clipped == last.frame || !clipped.contains(last.frame) || clipped.isNearDuplicate(of: last.frame) {
                    continue
                }
                controls.append(DetectedRegion(kind: .element, frame: clipped, windowID: window.windowID, ownerPID: pid))
            }
            previous = (request.hover, controls)
            resolve(controls)
        }
    }

    private func resolve(_ result: [DetectedRegion]) {
        guard let request = latest else { return }
        latest = nil
        request.timer?.cancel()
        for reply in request.replies.values { reply.resume(returning: result) }
    }
}

private extension CGRect {
    func surrounds(_ point: CGPoint) -> Bool { point.x > minX && point.x < maxX && point.y > minY && point.y < maxY }

    var isUsable: Bool {
        size.width > 0 && size.height > 0 && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite && !isInfinite
    }

    // WHY: Electron and SwiftUI rows often wrap one control in 3-5 nested AXGroups with <= 4pt padding or > 0.92 IoU.
    func isNearDuplicate(of inner: CGRect) -> Bool {
        let edgeDelta = max(
            abs(minX - inner.minX),
            abs(maxX - inner.maxX),
            abs(minY - inner.minY),
            abs(maxY - inner.maxY)
        )
        if edgeDelta <= 4 { return true }
        let outerArea = width * height
        guard outerArea > 0 else { return true }
        return (inner.width * inner.height) / outerArea > 0.92
    }
}
