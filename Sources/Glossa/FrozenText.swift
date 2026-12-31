import CoreGraphics
import GlossaCore

// WHY: Reading starts when the screen freezes, so letting go of the mouse does not wait for Vision.
@MainActor
final class FrozenText {
    typealias Read = @Sendable (CGImage) async throws -> ScreenText

    private var reads: [CGDirectDisplayID: Task<ScreenText, any Error>] = [:]
    private var ready: [CGDirectDisplayID: ScreenText] = [:]
    private var observers: [CGDirectDisplayID: @MainActor (ScreenText) -> Void] = [:]
    private var begin: (@MainActor () -> Void)?

    init(_ snapshots: [ScreenSnapshot], pointer: CGPoint, read: @escaping Read) {
        begin = { [weak self] in self?.start(snapshots, pointer: pointer, read: read) }
    }

    // WHY: Only Capture Text needs words before the pointer lifts. Translating waits for the more exact crop.
    func startIfNeeded() {
        let begin = begin
        self.begin = nil
        begin?()
    }

    private func start(_ snapshots: [ScreenSnapshot], pointer: CGPoint, read: @escaping Read) {
        let ordered = snapshots.filter { $0.frame.contains(pointer) } + snapshots.filter { !$0.frame.contains(pointer) }
        var previous: Task<ScreenText, any Error>?
        for snapshot in ordered {
            let before = previous, image = snapshot.image
            let task = Task.detached(priority: .userInitiated) {
                _ = await before?.result
                try Task.checkCancellation()
                return try await read(image)
            }
            reads[snapshot.displayID] = task
            previous = task
            Task { [weak self] in
                guard let text = try? await task.value, !task.isCancelled else { return }
                self?.finish(snapshot.displayID, text)
            }
        }
    }

    private func finish(_ display: CGDirectDisplayID, _ text: ScreenText) {
        ready[display] = text
        observers.removeValue(forKey: display)?(text)
    }

    func whenReady(_ display: CGDirectDisplayID, _ body: @escaping @MainActor (ScreenText) -> Void) {
        if let text = ready[display] { body(text) } else { observers[display] = body }
    }

    func reader(for display: CGDirectDisplayID, region: CGRect, direct: any ImageTextReading) -> RegionReader {
        let text = ready[display], read = reads.removeValue(forKey: display)
        cancel()
        if let text { return RegionReader(ready: text.lines(in: region), pending: nil, direct: direct, showsProgress: false) }
        let pending = read.map { read in
            Task {
                await withTaskCancellationHandler { try? await read.value.lines(in: region) } onCancel: { read.cancel() }
            }
        }
        return RegionReader(ready: nil, pending: pending, direct: direct, showsProgress: false)
    }

    func cancel() {
        begin = nil
        reads.values.forEach { $0.cancel() }
        reads = [:]
        ready = [:]
        observers = [:]
    }
}

struct RegionReader: Sendable {
    struct Reading: Sendable {
        var lines: [RecognizedLine]
        // WHY: The display read is immediate but slightly less exact, so the crop may still improve on it.
        var closer: Task<[RecognizedLine], any Error>?
    }

    let ready: [RecognizedLine]?
    let pending: Task<[RecognizedLine]?, Never>?
    let direct: any ImageTextReading
    var showsProgress = true

    func cancel() { pending?.cancel() }

    // WHY: An early release races the display against its crop, so it never waits longer than reading the crop alone.
    func read(_ image: CGImage, proofreads: Bool) async throws -> Reading {
        defer { cancel() }
        try Task.checkCancellation()
        if let ready { return Reading(lines: ready, closer: proofreads ? Task { try await direct.lines(in: image) } : nil) }
        if showsProgress { return try await CopyToast.whileReading { try await race(image, proofreads: proofreads) } }
        return try await race(image, proofreads: proofreads)
    }

    private func race(_ image: CGImage, proofreads: Bool) async throws -> Reading {
        enum Answer {
            case screen([RecognizedLine]?)
            case crop(Result<[RecognizedLine], any Error>)
        }
        let (answers, output) = AsyncStream<Answer>.makeStream()
        let closer = Task(priority: .userInitiated) { try await direct.lines(in: image) }
        let watchers = [
            Task { output.yield(.screen(await pending?.value)) },
            Task { output.yield(.crop(await closer.result)) },
        ]
        var keepsCrop = false
        defer {
            output.finish()
            watchers.forEach { $0.cancel() }
            if !keepsCrop { closer.cancel() }
        }
        var failure: (any Error)?, missed = false
        for await answer in answers {
            try Task.checkCancellation()
            switch answer {
            case .screen(let lines?):
                keepsCrop = proofreads && failure == nil
                return Reading(lines: lines, closer: keepsCrop ? closer : nil)
            case .screen(nil):
                if let failure { throw failure }
                missed = true
            case .crop(.success(let lines)): return Reading(lines: lines)
            case .crop(.failure(let error)):
                // WHY: A clean read that found nothing is an answer. A model error can still be covered by the display.
                if missed || error as? CaptureError == .noText { throw error }
                failure = error
            }
        }
        throw CancellationError()
    }
}
