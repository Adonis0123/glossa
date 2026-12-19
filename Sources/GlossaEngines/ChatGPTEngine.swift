import Foundation
import GlossaCore
import os

public struct ChatGPTEngine: ImageTranslationEngine {
    public let kind = EngineKind.chatGPT
    public let displayName = "ChatGPT"
    public var supportsImageInput: Bool { ModelCatalog.supportsImageInput(for: .chatGPT, model: model) }
    private let account: ChatGPTAccountService
    private let model: String
    private let session: URLSession
    public init(account: ChatGPTAccountService, model: String = "", session: URLSession = URLSession(configuration: .ephemeral)) {
        self.account = account; self.model = model.trimmingCharacters(in: .whitespacesAndNewlines); self.session = session
    }
    public func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            let token = try await account.accessToken()
            try Task.checkCancellation()
            let data = try await account.catalog(token: token, session: session)
            try Task.checkCancellation()
            do {
                let chosen = try Self.selectModel(data, preferred: model)
                Logger(subsystem: AppIdentity.bundleID, category: "engines").notice("chatGPT model \(chosen, privacy: .public)")
                var body: [String: Any] = ["model": chosen, "stream": true, "store": false,
                    "instructions": Self.instructions(for: request),
                    // WHY: The SIWC inference contract takes `input` as a list of role/content messages.
                    "input": [["role": "user", "content": request.text]]]
                let lowerModel = chosen.lowercased()
                if !lowerModel.contains("-pro") {
                    if lowerModel.hasPrefix("gpt-6") || lowerModel.hasPrefix("gpt-5.") {
                        body["reasoning"] = ["effort": "none"]
                    } else if lowerModel.hasPrefix("gpt-5") {
                        body["reasoning"] = ["effort": "minimal"]
                    }
                }
                try await HTTP.stream(HTTP.request(url: URL(string: "https://api.openai.com/v1/responses")!, body: body, token: token), session: session, format: .responses, into: continuation)
            } catch {
                // WHY: A cancelled request or a rate limit says nothing about model availability.
                if !Task.isCancelled, !(error is CancellationError), !(error is URLError),
                   (error as? EngineError) != .rateLimited {
                    await account.invalidateCatalog()
                }
                throw error
            }
        }
    }
    public func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation] {
        guard !paragraphs.isEmpty else { return [] }
        let token = try await account.accessToken()
        try Task.checkCancellation()
        let data = try await account.catalog(token: token, session: session)
        try Task.checkCancellation()
        do {
            let chosen = try Self.selectModel(data, preferred: model)
            let prompt = try ImageVisionProtocol.userPrompt(
                paragraphs: paragraphs,
                imagePixelWidth: image.pixelWidth,
                imagePixelHeight: image.pixelHeight
            )
            var body: [String: Any] = [
                "model": chosen,
                "stream": true,
                "store": false,
                "instructions": ImageVisionProtocol.systemPrompt(),
                "input": [[
                    "role": "user",
                    "content": [
                        ["type": "input_image", "image_url": image.dataURL, "detail": "auto"],
                        ["type": "input_text", "text": prompt],
                    ],
                ]],
            ]
            let lowerModel = chosen.lowercased()
            if !lowerModel.contains("-pro") {
                if lowerModel.hasPrefix("gpt-6") || lowerModel.hasPrefix("gpt-5.") {
                    body["reasoning"] = ["effort": "none"]
                } else if lowerModel.hasPrefix("gpt-5") {
                    body["reasoning"] = ["effort": "minimal"]
                }
            }
            let raw = try await HTTP.streamText(
                HTTP.request(url: URL(string: "https://api.openai.com/v1/responses")!, body: body, token: token),
                session: session,
                format: .responses
            )
            return try ImageVisionProtocol.parseResponse(raw, expected: paragraphs)
        } catch {
            if !Task.isCancelled, !(error is CancellationError), !(error is URLError),
               (error as? EngineError) != .rateLimited {
                await account.invalidateCatalog()
            }
            throw error
        }
    }

    static func instructions(for request: TranslationRequest) -> String {
        translationInstructions(for: request)
    }

    static func fetchAvailableModels(account: ChatGPTAccountService, session: URLSession) async throws -> [String] {
        await account.invalidateCatalog()
        let token = try await account.accessToken()
        let data = try await account.catalog(token: token, session: session)
        return try parseAvailableTextModels(data)
    }

    static func parseCatalogModels(_ data: Data) throws -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw EngineError.invalidResponse("Couldn't load the ChatGPT model list") }
        // ChatGPT-token catalog: https://developers.openai.com/siwc/quickstart
        if let models = json["models"] as? [[String: Any]] {
            return models.filter { $0["visibility"] as? String == "list" }.compactMap { $0["slug"] as? String }
        } else if let models = json["data"] as? [[String: Any]] {
            return models.compactMap { $0["id"] as? String }
        }
        throw EngineError.invalidResponse("Couldn't load the ChatGPT model list")
    }

    static func parseAvailableTextModels(_ data: Data) throws -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for id in try parseCatalogModels(data) where ModelCatalog.isSupportedTextModelId(id) {
            if seen.insert(id.lowercased()).inserted { result.append(id) }
        }
        return result
    }

    static func selectModel(_ data: Data, preferred: String) throws -> String {
        let available = try parseCatalogModels(data)
        let preferred = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preferred.isEmpty {
            guard available.contains(preferred) else { throw EngineError.notConfigured("This model is unavailable on the selected ChatGPT plan") }
            return preferred
        }
        for candidate in ["gpt-6-luna", "gpt-6.1-sol", "gpt-6.2-sol", "gpt-6-astra", "gpt-6.3-astra"] where available.contains(candidate) { return candidate }
        guard let first = available.first else { throw EngineError.notConfigured("No models are available on this ChatGPT plan") }
        return first
    }
}
