import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

private let localWord = [OCRLine(text: "ticket", box: .zero)]
private let localizedWord = [OCRLine(text: "乗車券", box: .zero)]

@Test func aCompletedCaptureIncludingABlankNeverStartsAnExtraPass() async throws {
    for value in [localWord, []] {
        let calls = Mutex<[Bool]>([])
        let result = try await VisionImageTextReader.readCapture(after: .seconds(5)) { automatic in
            calls.withLock { $0.append(automatic) }
            return value
        }
        #expect(result == value)
        #expect(calls.withLock { $0 } == [true])
    }
}

@Test func slowCaptureUsesOneBilingualResultAndCancelsTheColdStart() async throws {
    let calls = Mutex<[Bool]>([])
    let result = try await VisionImageTextReader.readCapture(after: .milliseconds(10)) { automatic in
        calls.withLock { $0.append(automatic) }
        guard automatic else { return localWord }
        try await Task.sleep(for: .seconds(5))
        return localizedWord
    }
    #expect(result == localWord)
    #expect(calls.withLock { $0.filter { !$0 }.count } == 1)
}

@Test func emptyOrFailedBackupKeepsWaitingForTheMultilingualText() async throws {
    for fail in [true, false] {
        let (ready, gate) = AsyncStream<Void>.makeStream()
        let attempts = Mutex(0)
        let result = try await VisionImageTextReader.readCapture(after: .zero) { automatic in
            if automatic {
                for await _ in ready { break }
                return localizedWord
            }
            attempts.withLock { $0 += 1 }
            gate.finish()
            if fail { throw CaptureError.noText }
            return []
        }
        #expect(result == localizedWord)
        #expect(attempts.withLock { $0 } == 1)
    }
}

@Test func aModelErrorFallsBackEvenOnLargeImagesWhileCancellationDoesNot() async throws {
    let recovered = try await VisionImageTextReader.readCapture(after: nil) { automatic in
        if automatic { throw CaptureError.noText }
        return localWord
    }
    #expect(recovered == localWord)
    let calls = Mutex(0)
    await #expect(throws: CancellationError.self) {
        try await VisionImageTextReader.readCapture(after: .seconds(5)) { _ in
            calls.withLock { $0 += 1 }
            throw CancellationError()
        }
    }
    #expect(calls.withLock { $0 } == 1)
    await #expect(throws: CaptureError.noText) {
        try await VisionImageTextReader.readCapture(after: nil) { _ in throw CaptureError.noText }
    }
}

@Test func closingAReadingCaptureStopsItsPendingTimer() async throws {
    let (ready, gate) = AsyncStream<Void>.makeStream()
    let calls = Mutex<[Bool]>([])
    let job = Task {
        try await VisionImageTextReader.readCapture(after: .seconds(5)) { automatic in
            calls.withLock { $0.append(automatic) }
            gate.finish()
            try await Task.sleep(for: .seconds(10))
            return localWord
        }
    }
    for await _ in ready { break }
    job.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(calls.withLock { $0 } == [true])
}

private func heading(_ text: String, y: CGFloat = 20) -> OCRLine {
    let box = CGRect(x: 10, y: y, width: 230, height: 25)
    return OCRLine(text: text, box: box, segments: [.init(range: 0..<text.count, box: box)])
}

@Test func aSecondReadingCanRestoreHeadingSpacesWithMatchingBoxesOnly() {
    let merged = heading("FASTTRAIN TIMES,RETURNPASS")
    let spaced = heading("FAST TRAIN TIMES, RETURN PASS", y: 21)
    let stray = heading("FAST TRAIN TIMES, RETURN PASS", y: 39)
    let invalid = [
        stray, heading("FAST TRAIN TIMES, RETURN BASS"), heading("FAST TRAIN TIMES. RETURN PASS"),
        heading("FAST TRAINTIMES, RETURN PASS"), heading("FASTTRAIN TIMES,RETURNPASS "),
        OCRLine(text: spaced.text, box: spaced.box)
    ]
    #expect(LatinWordBoundaries.reconcile([merged], with: invalid) == [merged])
    #expect(LatinWordBoundaries.reconcile([merged], with: invalid + [spaced]) == [spaced])
}

@Test func aSecondReadingProtectsNamesCodesAndMixedScripts() {
    for text in ["高速 FASTTRAIN TIMES", "MAPLE42 TICKET", "FASTTRAIN_URL", "Tiếng Việt", "PATH/READONLY",
                 "VIDEO@SAMPLE.COM", "WiFi Nearby", "MacBook Pro", "fasttrain TIMES", "AB RECORD11"] {
        #expect(!LatinWordBoundaries.needsReview(text))
    }
    let mixed = heading("Use wwW to test")
    let confirmed = heading("Use WWW to test")
    #expect(LatinWordBoundaries.reconcile([mixed], with: [heading("USE WWW TO TEST")]) == [mixed])
    #expect(LatinWordBoundaries.reconcile([mixed], with: [confirmed]) == [confirmed])
}
