import AVFAudio
import Foundation
import GlossaCore

@MainActor
protocol SpeechAudioPlaying: AnyObject {
    func start(sampleRate: Int, onDrain: @escaping @MainActor () -> Void) throws
    func enqueue(_ samples: [Float])
    func finishScheduling()
    func stop()
}

// WHY: Stream Float32 PCM chunks directly to CoreAudio in memory with fade edges and zero disk writes.
@MainActor
final class AVSpeechAudioPlayer: SpeechAudioPlaying {
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var currentSampleRate: Int?
    private var configObserver: NSObjectProtocol?
    private var sessionID: UInt64 = 0
    private var pendingBuffers = 0
    private var finishedScheduling = false
    private var isFirstChunk = true
    private var onDrain: (@MainActor () -> Void)?

    isolated deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    func start(sampleRate: Int, onDrain: @escaping @MainActor () -> Void) throws {
        stop()
        guard sampleRate > 0 else { throw SpeechEngineError.synthesisFailed("Invalid sample rate \(sampleRate)") }
        sessionID &+= 1
        pendingBuffers = 0
        finishedScheduling = false
        isFirstChunk = true
        self.onDrain = onDrain

        try ensureEngine(sampleRate: sampleRate)
        if let playerNode {
            playerNode.volume = 1.0
            if !playerNode.isPlaying { playerNode.play() }
        }
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty, let playerNode, let sampleRate = currentSampleRate,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        guard let channel = buffer.floatChannelData?[0] else { return }

        var shaped = samples
        if isFirstChunk {
            isFirstChunk = false
            Self.applyFadeIn(&shaped, sampleRate: sampleRate, durationMs: 5)
        }
        for index in 0..<shaped.count {
            channel[index] = max(-1.0, min(1.0, shaped[index]))
        }

        pendingBuffers += 1
        let activeSession = sessionID
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == activeSession else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                if self.finishedScheduling && self.pendingBuffers == 0 {
                    let callback = self.onDrain
                    self.onDrain = nil
                    callback?()
                }
            }
        }
        if !playerNode.isPlaying { playerNode.play() }
    }

    func finishScheduling() {
        finishedScheduling = true
        if pendingBuffers == 0 {
            let callback = onDrain
            onDrain = nil
            callback?()
        }
    }

    func stop() {
        sessionID &+= 1
        pendingBuffers = 0
        finishedScheduling = false
        onDrain = nil
        if let playerNode {
            playerNode.volume = 0
            playerNode.stop()
            playerNode.reset()
            playerNode.volume = 1.0
        }
    }

    private func ensureEngine(sampleRate: Int) throws {
        if engine == nil {
            let newEngine = AVAudioEngine()
            let newPlayer = AVAudioPlayerNode()
            newEngine.attach(newPlayer)
            engine = newEngine
            playerNode = newPlayer
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: newEngine,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.currentSampleRate = nil
                }
            }
        }
        guard let engine, let playerNode else { return }
        if currentSampleRate != sampleRate {
            playerNode.stop()
            engine.disconnectNodeOutput(playerNode)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1) else {
                throw SpeechEngineError.synthesisFailed("Unsupported audio format \(sampleRate) Hz")
            }
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            currentSampleRate = sampleRate
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    static func applyFadeIn(_ samples: inout [Float], sampleRate: Int, durationMs: Int = 5) {
        let count = min(samples.count, max(1, sampleRate * durationMs / 1000))
        guard count > 1 else { return }
        for index in 0..<count {
            samples[index] *= Float(index) / Float(count)
        }
    }

    static func applyFadeOut(_ samples: inout [Float], sampleRate: Int, durationMs: Int = SpeechCatalog.fadeOutMs) {
        let count = min(samples.count, max(1, sampleRate * durationMs / 1000))
        guard count > 1 else { return }
        let start = samples.count - count
        for offset in 0..<count {
            samples[start + offset] *= Float(count - 1 - offset) / Float(count)
        }
    }
}
