import CoreGraphics
import Foundation
import Testing
@testable import GlossaCore

@Test func imageVisionProtocolPromptsParsingAndModelCapabilities() throws {
    let inputs = [
        ImageParagraphInput(index: 0, ocrText: "Hel1o", bounds: CGRect(x: 100, y: 50, width: 200, height: 100), sourceLanguage: Locale.Language(identifier: "de"), targetLanguage: TargetLanguageRule.chinese),
        ImageParagraphInput(index: 1, ocrText: "Locked", bounds: CGRect(x: 0, y: 200, width: 400, height: 50), targetLanguage: TargetLanguageRule.chinese, isSourceCorrected: true),
    ]
    let prompt = try ImageVisionProtocol.userPrompt(paragraphs: inputs, imagePixelWidth: 400, imagePixelHeight: 400)
    #expect(prompt.contains("[125,250,375,750]") && prompt.contains("\"userEdited\":true") && prompt.contains("\"source\":\"German (de)\""))
    let fenced = "Here is the result:\n```json\n{\"Paragraphs\":[{\"index\":true,\"translation\":\"bool\"},{\"index\":1e30,\"translation\":\"overflow\"},{\"Index\":0,\"Source\":\"Hello\",\"Translation\":\"你好\"},{\"index\":1,\"source\":\"Overwrite\",\"translation\":\"锁定\"},{\"index\":99,\"translation\":\"ignore\"},{\"index\":0,\"translation\":\"dup\"}]}\n```"
    #expect(try ImageVisionProtocol.parseResponse(fenced, expected: inputs) == [
        ImageParagraphTranslation(index: 0, correctedSourceText: "Hello", translatedText: "你好"),
        ImageParagraphTranslation(index: 1, correctedSourceText: nil, translatedText: "锁定"),
    ])
    #expect(throws: EngineError.self) { _ = try ImageVisionProtocol.parseResponse("not json", expected: inputs) }
    var bounded = "", total = 0
    try ImageVisionProtocol.appendBounded(&bounded, totalBytes: &total, piece: "ok")
    #expect(bounded == "ok" && total == 2)
    #expect(throws: EngineError.self) { try ImageVisionProtocol.appendBounded(&bounded, totalBytes: &total, piece: String(repeating: "a", count: ImageVisionProtocol.maxResponseBytes)) }
    #expect(ImageVisionProtocol.isLikelyVisionUnsupported(EngineError.invalidResponse("image_url is not supported")))
    #expect(ImageVisionProtocol.isLikelyVisionUnsupported(EngineError.network("HTTP 415")))
    #expect(!ImageVisionProtocol.isLikelyVisionUnsupported(URLError(.timedOut)))
    #expect(!ImageVisionProtocol.isLikelyVisionUnsupported(EngineError.network("HTTP 400")))
    #expect(!ImageVisionProtocol.isLikelyVisionUnsupported(EngineError.invalidResponse("Provider returned a stream error")))
    #expect(!ImageVisionProtocol.isLikelyVisionUnsupported(EngineError.invalidResponse("Responses request failed")))
    for err: EngineError in [.rateLimited, .unauthorized, .timeout, .contentBlocked] { #expect(!ImageVisionProtocol.isLikelyVisionUnsupported(err)) }
    #expect(ModelCatalog.supportsImageInput(for: .gemini) && ModelCatalog.supportsImageInput(for: .chatGPT) && ModelCatalog.supportsImageInput(for: .claudeCode))
    #expect(!ModelCatalog.supportsImageInput(for: .apple) && !ModelCatalog.supportsImageInput(for: .googleCloud))
    #expect(!ModelCatalog.supportsImageInput(for: .apiKey, model: "deepseek-chat", apiKeyBaseURL: "https://api.deepseek.com/v1"))
    #expect(!ModelCatalog.supportsImageInput(for: .apiKey, model: "qwen3:8b", apiKeyBaseURL: "http://localhost:11434/v1"))
    #expect(ModelCatalog.supportsImageInput(for: .apiKey, model: "qwen2.5vl:7b", apiKeyBaseURL: "http://localhost:11434/v1"))
    #expect(ModelCatalog.supportsImageInput(for: .apiKey, model: "gemma3:4b", apiKeyBaseURL: "http://localhost:11434/v1"))
    #expect(ModelCatalog.quickModelPresets(for: .gemini).count == ModelCatalog.geminiPresets.count)
    #expect(ModelCatalog.effectiveModelId(for: .gemini, configuredModel: "") == ModelCatalog.defaultGeminiModel)
    #expect(ModelCatalog.formatQuickModelLabel(for: .chatGPT, configuredModel: "", chinese: true) == "自动")
}

@Test func selectionFloatFilterGestureAndSettingsPersistence() async throws {
    #expect(SelectionFloatFilter.translatableText(from: "  Hello world  ") == "Hello world")
    #expect(SelectionFloatFilter.translatableText(from: "  你好世界 ") == "你好世界")
    #expect(SelectionFloatFilter.translatableText(from: "   ") == nil && SelectionFloatFilter.translatableText(from: "12345.67 !!!") == nil)
    #expect(SelectionFloatFilter.translatableText(from: String(repeating: "a", count: SelectionFloatFilter.maxLength + 1)) == nil)
    var gesture = SelectionFloatGesture()
    gesture.mouseDown(at: CGPoint(x: 100, y: 100), timestamp: 1.0, hasDisqualifyingModifiers: false)
    let shortClick = gesture.mouseUp(at: CGPoint(x: 104, y: 103), timestamp: 1.1, clickCount: 1, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    gesture.mouseDown(at: CGPoint(x: 100, y: 100), timestamp: 2.0, hasDisqualifyingModifiers: false)
    gesture.mouseDragged(to: CGPoint(x: 140, y: 100), hasDisqualifyingModifiers: false)
    let dragFired = gesture.mouseUp(at: CGPoint(x: 140, y: 100), timestamp: 2.3, clickCount: 1, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    gesture.mouseDown(at: CGPoint(x: 100, y: 100), timestamp: 3.0, hasDisqualifyingModifiers: true)
    let modifiedDrag = gesture.mouseUp(at: CGPoint(x: 150, y: 100), timestamp: 3.2, clickCount: 1, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    gesture.mouseDown(at: CGPoint(x: 200, y: 200), timestamp: 4.0, hasDisqualifyingModifiers: false)
    let doubleClick = gesture.mouseUp(at: CGPoint(x: 200, y: 200), timestamp: 4.05, clickCount: 2, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    gesture.mouseDown(at: CGPoint(x: 300, y: 300), timestamp: 10.0, hasDisqualifyingModifiers: false)
    let firstClick = gesture.mouseUp(at: CGPoint(x: 300, y: 300), timestamp: 10.05, clickCount: 1, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    gesture.mouseDown(at: CGPoint(x: 302, y: 301), timestamp: 10.25, hasDisqualifyingModifiers: false)
    let rapidSecond = gesture.mouseUp(at: CGPoint(x: 302, y: 301), timestamp: 10.30, clickCount: 1, doubleClickInterval: 0.5, hasDisqualifyingModifiers: false)
    #expect(!shortClick && dragFired && !modifiedDrag && doubleClick && !firstClick && rapidSecond)
    let legacy = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
    #expect(!legacy.showSelectionFloat && legacy.useVisionForAiEngines && !legacy.speech.cloudEnabled && legacy.speech.rate == .normal && legacy.speech.preferredPackId == SpeechCatalog.defaultPackId)
    let updated = legacy.engines.settingModel("gemini-helium", for: .gemini).settingModel("sonnet", for: .claudeCode)
    #expect(updated.model(for: .gemini) == "gemini-helium" && updated.model(for: .claudeCode) == "sonnet")
    let rulesURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared/conformance/speech-rules.json")
    let rules = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: rulesURL)) as? [String: Any])
    for item in try #require(rules["normalizationCases"] as? [[String: Any]]) { #expect(SpeechTextFrontEnd.normalize(try #require(item["input"] as? String), language: try #require(item["lang"] as? String)) == (item["expected"] as? String)) }
    for item in try #require(rules["chunkingCases"] as? [[String: Any]]) {
        let chunks = SpeechTextFrontEnd.chunkForStreaming(try #require(item["input"] as? String), language: try #require(item["lang"] as? String))
        if let exact = item["expectedChunks"] as? [String] { #expect(chunks == exact) }
        if let minCount = item["expectedMinChunks"] as? Int { #expect(chunks.count >= minCount) }
        if let maxFirst = item["firstChunkMaxLength"] as? Int { #expect((chunks.first?.count ?? 999) <= maxFirst) }
    }
    for item in try #require(rules["segmentationCases"] as? [[String: Any]]) { #expect(SpeechTextFrontEnd.segmentByScript(try #require(item["input"] as? String), hostLanguage: try #require(item["hostLang"] as? String)).map(\.language) == (item["expectedLangs"] as? [String])) }
    for item in try #require(rules["routingCases"] as? [[String: Any]]) {
        let pack = item["installedNeuralPack"] as? String
        let plan = SpeechRoutingPolicy.plan(cloudSpeechEnabled: try #require(item["cloudSpeechEnabled"] as? Bool), cloudProviderReady: try #require(item["cloudProviderReady"] as? Bool), installedPackIDs: pack.map { [$0] } ?? [], preferredPackID: pack, language: try #require(item["language"] as? String))
        #expect(plan.primary.rawValue == (item["expectedPrimary"] as? String) && plan.fallback?.rawValue == (item["expectedFallback"] as? String) && plan.allowNetwork == (item["allowNetwork"] as? Bool))
    }
    await MainActor.run {
        let cache = SpeechAudioCache(capacity: 2, maxTotalBytes: 32, lifetime: .seconds(60))
        let k1 = SpeechAudioCache.Key(text: "a", language: "en", backend: .localNeural, voiceID: "v", speed: 1.0)!, k2 = SpeechAudioCache.Key(text: "A", language: "en", backend: .localNeural, voiceID: "v", speed: 1.0)!, k3 = SpeechAudioCache.Key(text: "b", language: "en", backend: .localNeural, voiceID: "v", speed: 1.0)!
        cache.store(SpeechAudioClip(samples: [0.1, 0.2, 0.3, 0.4], sampleRate: 24000), for: k1); cache.store(SpeechAudioClip(samples: [0.5, 0.6, 0.7, 0.8], sampleRate: 24000), for: k2)
        #expect(cache.clip(for: k1)?.samples.first == 0.1 && cache.clip(for: k2)?.samples.first == 0.5)
        cache.store(SpeechAudioClip(samples: [0.9, 1.0, 0.1, 0.2], sampleRate: 24000), for: k3); #expect(cache.count == 2 && cache.clip(for: k2) != nil && cache.clip(for: k1) == nil)
        cache.retire(); cache.store(SpeechAudioClip(samples: [0.1], sampleRate: 24000), for: k1); #expect(cache.count == 0)
    }
}

@Test func browserNativeMessagingProtocolSafetyAndRequestHandling() throws {
    let payload = Data(#"{"action":"ping"}"#.utf8)
    let framed = NativeMessageFraming.encode(payload)
    var offset = 0
    let decoded = try NativeMessageFraming.readMessage(maxBytes: 1024) { count in
        let end = min(offset + min(count, 3), framed.count); let slice = framed[offset..<end]; offset = end; return Data(slice)
    }
    let eof = try NativeMessageFraming.readMessage(maxBytes: 1024) { _ in Data() }
    #expect(decoded == payload && eof == nil)
    #expect(throws: NativeMessageFraming.FramingError.messageTooLarge) {
        var idx = 0
        _ = try NativeMessageFraming.readMessage(maxBytes: 4) { count in let end = min(idx + count, framed.count); let s = framed[idx..<end]; idx = end; return Data(s) }
    }
    #expect(throws: NativeMessageFraming.FramingError.truncated) {
        var sent = false
        _ = try NativeMessageFraming.readMessage(maxBytes: 1024) { _ in defer { sent = true }; return sent ? Data() : Data([5, 0, 0, 0, 65, 66]) }
    }
    let manifestData = BrowserNativeMessaging.buildManifestJSON(executablePath: "/Applications/Glossa.app/Contents/MacOS/GlossaBrowserHost", extraExtensionIDs: ["invalid", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"])
    let manifestText = try #require(String(data: manifestData, encoding: .utf8))
    #expect(manifestText.contains("/Applications/Glossa.app/Contents/MacOS/GlossaBrowserHost") && !manifestText.contains(#"\/Applications"#))
    let origins = try #require((JSONSerialization.jsonObject(with: manifestData) as? [String: Any])?["allowed_origins"] as? [String])
    #expect(origins == ["chrome-extension://\(BrowserNativeMessaging.defaultExtensionID)/", "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"])

    let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-nm-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: sandbox) }
    let tempRoot = sandbox.appendingPathComponent("browser-tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    let safeFile = tempRoot.appendingPathComponent("chrome-123.png"), staleFile = tempRoot.appendingPathComponent("chrome-old.png"), outside = sandbox.appendingPathComponent("chrome-escape.png"), link = tempRoot.appendingPathComponent("chrome-link.png")
    try Data("new".utf8).write(to: safeFile); try Data("old".utf8).write(to: staleFile); try Data("out".utf8).write(to: outside)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: staleFile.path)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    #expect(BrowserNativeMessaging.isSafeTempImagePath(safeFile.path, tempRoot: tempRoot))
    #expect(!BrowserNativeMessaging.isSafeTempImagePath(outside.path, tempRoot: tempRoot))
    #expect(!BrowserNativeMessaging.isSafeTempImagePath(tempRoot.appendingPathComponent("../chrome-escape.png").path, tempRoot: tempRoot))
    #expect(!BrowserNativeMessaging.isSafeTempImagePath(tempRoot.appendingPathComponent("other.png").path, tempRoot: tempRoot))
    #expect(!BrowserNativeMessaging.isSafeTempImagePath(link.path, tempRoot: tempRoot))
    BrowserNativeMessaging.cleanupStaleTempImages(tempRoot: tempRoot, maxAge: 3600)
    #expect(FileManager.default.fileExists(atPath: safeFile.path) && !FileManager.default.fileExists(atPath: staleFile.path))

    let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true), fakeApps = sandbox.appendingPathComponent("Apps", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeHome.appendingPathComponent("Library/Application Support/Google/Chrome"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: fakeApps.appendingPathComponent("Microsoft Edge.app"), withIntermediateDirectories: true)
    let dests = BrowserNativeMessaging.browserManifestDestinations(home: fakeHome, applicationsDirectories: [fakeApps])
    #expect(dests.count == 2 && dests.contains { $0.path.contains("Google/Chrome/NativeMessagingHosts/") } && dests.contains { $0.path.contains("Microsoft Edge/NativeMessagingHosts/") })

    #expect(BrowserNativeMessaging.handleNativeRequest(payload, version: "0.7.0", tempRoot: tempRoot, isAppRunning: { false }, dispatch: { _ in .pong(running: false, version: "0.7.0") }) == .pong(running: false, version: "0.7.0"))
    #expect(BrowserNativeMessaging.handleNativeRequest(payload, version: "0.7.0", tempRoot: tempRoot, isAppRunning: { false }, dispatch: { _ in .pong(running: true, version: "0.7.1") }) == .pong(running: true, version: "0.7.1"))
    #expect(!BrowserNativeMessaging.handleNativeRequest(payload, version: "0.7.0", tempRoot: tempRoot, isAppRunning: { false }, dispatch: { _ in .failure("Malformed IPC response.") }).ok)
    var received: BrowserIPCCommand?
    #expect(BrowserNativeMessaging.handleNativeRequest(Data(#"{"action":"translateText","text":"  Hello  "}"#.utf8), version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { received = $0; return .ok }).ok && received == .translateText(text: "Hello"))
    let huge = try JSONSerialization.data(withJSONObject: ["action": "translateText", "text": String(repeating: "a", count: BrowserNativeMessaging.maxTextBytes + 1)])
    #expect(!BrowserNativeMessaging.handleNativeRequest(huge, version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { _ in .ok }).ok)
    let b64 = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
    var staged = "", failed = ""
    let imgOK = BrowserNativeMessaging.handleNativeRequest(try JSONSerialization.data(withJSONObject: ["action": "translateImage", "mimeType": "image/jpeg", "imageBase64": b64]), version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { if case .translateImage(let p, let d) = $0 { staged = p; #expect(d) }; return .ok })
    #expect(imgOK.ok && staged.hasSuffix(".jpg") && FileManager.default.fileExists(atPath: staged))
    let imgFail = BrowserNativeMessaging.handleNativeRequest(try JSONSerialization.data(withJSONObject: ["action": "translateImage", "mimeType": "image/png", "imageBase64": b64]), version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { if case .translateImage(let p, _) = $0 { failed = p }; return .failure("off") })
    #expect(!imgFail.ok && !failed.isEmpty && !FileManager.default.fileExists(atPath: failed))
    #expect(!BrowserNativeMessaging.handleNativeRequest(Data(#"{"action":"translateImage","imageBase64":"bad!!!"}"#.utf8), version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { _ in .ok }).ok)
    #expect(!BrowserNativeMessaging.handleNativeRequest(Data(#"{"action":"unknown"}"#.utf8), version: "0.7.0", tempRoot: tempRoot, isAppRunning: { true }, dispatch: { _ in .ok }).ok)
}
