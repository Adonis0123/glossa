import AppKit
import Observation

/// The eyes in the menu bar. They move only while something is being worked on.
@MainActor
final class MenuBarEyes {
    enum Source: Hashable { case writing, popover, image }
    enum Work: Equatable { case none, busy, succeeded }
    enum Mood: Equatable { case resting, working, happy, asleep }

    var onChange: (NSImage) -> Void = { _ in }
    var isAsleep = false { didSet { if isAsleep != oldValue { refresh() } } }
    private var busy: Set<Source> = []
    private var isSmiling = false
    private var smile: Task<Void, Never>?
    private var ticker: Timer?
    private var workingSince: TimeInterval?
    private var watches: [Source: Int] = [:]

    var mood: Mood { !busy.isEmpty ? .working : isSmiling ? .happy : isAsleep ? .asleep : .resting }

    func report(_ work: Work, from source: Source) {
        let wasBusy = busy.contains(source)
        guard wasBusy != (work == .busy) else { return }
        smile?.cancel()
        isSmiling = false
        if work == .busy {
            busy.insert(source)
        } else {
            busy.remove(source)
            if work == .succeeded, busy.isEmpty { smileBriefly() }
        }
        refresh()
    }

    /// Follows an observable value in place of whatever this source followed before.
    func follow(_ source: Source, _ work: @escaping @MainActor () -> Work) {
        let watch = watches[source, default: 0] + 1
        watches[source] = watch
        track(source, watch, work)
    }

    func unfollow(_ source: Source) {
        watches[source, default: 0] += 1
        report(.none, from: source)
    }

    private func track(_ source: Source, _ watch: Int, _ work: @escaping @MainActor () -> Work) {
        guard watches[source] == watch else { return }
        let now = withObservationTracking(work) { [weak self] in
            Task { @MainActor in self?.track(source, watch, work) }
        }
        report(now, from: source)
    }

    private func smileBriefly() {
        isSmiling = true
        smile = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            self?.isSmiling = false
            self?.refresh()
        }
    }

    private func refresh() {
        guard mood == .working else {
            ticker?.invalidate()
            ticker = nil
            workingSince = nil
            onChange(Self.image(mood))
            return
        }
        // WHY: Overlapping tasks are one stretch of work, so a new one must not restart the time limit.
        guard workingSince == nil else { return }
        let started = ProcessInfo.processInfo.systemUptime
        workingSince = started
        onChange(Self.image(.working))
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let timer = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                // WHY: A request that hangs must not keep redrawing the menu bar.
                guard let self, elapsed < 30, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { self?.ticker?.invalidate(); return }
                self.onChange(Self.image(.working, at: elapsed))
            }
        }
        // WHY: The default mode stops while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    static func image(_ mood: Mood, at time: TimeInterval = 0) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            draw(mood, at: time)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = UIStrings.appName
        return image
    }

    private static func draw(_ mood: Mood, at time: TimeInterval) {
        let radius = 5.3, line = 1.35, pupil = 2.6
        NSColor.black.set()
        for x in [11 - radius + line / 2, 11 + radius - line / 2] {
            let center = NSPoint(x: x, y: 9)
            let look: NSPoint
            switch mood {
            case .happy, .asleep:
                let lid = NSBezierPath()
                let up = mood == .happy
                lid.appendArc(withCenter: NSPoint(x: x, y: up ? 11 : 7), radius: 3.9, startAngle: up ? 205 : 25, endAngle: up ? 335 : 155)
                lid.lineWidth = 1.7
                lid.lineCapStyle = .round
                lid.stroke()
                continue
            case .resting: look = NSPoint(x: 0.62, y: 0.62)
            case .working: look = NSPoint(x: -0.9 * cos(time * 2 * .pi / 1.3), y: 0.3)
            }
            let ring = NSBezierPath(ovalIn: NSRect(x: x, y: 9, width: 0, height: 0).insetBy(dx: line / 2 - radius, dy: line / 2 - radius))
            ring.lineWidth = line
            ring.stroke()
            let reach = radius - line - pupil + 0.15
            NSBezierPath(ovalIn: NSRect(x: center.x + look.x * reach - pupil, y: center.y + look.y * reach - pupil,
                                        width: pupil * 2, height: pupil * 2)).fill()
        }
    }
}
