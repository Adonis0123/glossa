import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

private let localWord = [OCRLine(text: "ticket", box: .zero)]
private let localizedWord = [OCRLine(text: "乗車券", box: .zero)]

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
    #expect(!LatinWordBoundaries.needsReview("高速 FASTTRAIN TIMES"))
    #expect(!LatinWordBoundaries.needsReview("VIDEO@SAMPLE.COM"))
}

@Test func visionBoxesMakeGraphemeStopsWithoutStretchingSpacesToTheOrigin() throws {
    let text = "中文 Wi e\u{301}👩🏿‍💻!"
    let first = CGRect(x: 30, y: 8, width: 19, height: 16)
    let second = CGRect(x: 49, y: 8, width: 23, height: 16)
    let latin = CGRect(x: 82, y: 8, width: 48, height: 16)
    let accents = CGRect(x: 144, y: 8, width: 48, height: 16)
    let samples: [CGRect?] = [first, second, .zero, latin, latin, CGRect(x: 0, y: 48, width: 0, height: 0), accents, accents, nil]
    let segments = VisionImageTextReader.segments(in: text) { range in
        #expect(text[range].count == 1)
        return samples[text.distance(from: text.startIndex, to: range.lowerBound)]
    }
    try #require(segments.map(\.range) == [0..<1, 1..<2, 3..<4, 4..<5, 6..<7, 7..<8])
    #expect(segments[0].box == first && segments[1].box == second)
    #expect(segments[2].box.width > 2 * segments[3].box.width)
    #expect(segments[2].box.union(segments[3].box) == latin)
    #expect(segments[4].box.union(segments[5].box) == accents)
    let line = OCRLine(text: text, box: first.union(accents), segments: segments)
    let map = TextSelectionMap([line], size: CGSize(width: 240, height: 48)) { $0.map { _ in 1 } }
    let selection = try #require(map.selection(from: CGPoint(x: 49, y: 12), to: CGPoint(x: segments[2].box.maxX, y: 12)))
    #expect(map.text(of: selection) == "文 W")
    #expect(map.character(at: CGPoint(x: 1, y: 12)) == nil)
}
