import Foundation
import GlossaCore

/// A single stateless GenerateContent call. No agent process, conversation or model discovery.
struct GeminiEngine: TranslationEngine {
    let kind = EngineKind.gemini
    let displayName = "Gemini"
    let secrets: any SecretStoring
    let session: URLSession

    static func key(in secrets: any SecretStoring) -> String? {
        guard let raw = try? secrets.secret(for: .geminiKey), SecretKey.validGeminiKey(raw) else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            try Task.checkCancellation()
            guard let key = Self.key(in: secrets) else {
                throw EngineError.notConfigured("Add a Gemini API key from Google AI Studio.")
            }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": translationInstructions(for: request)]]],
                "contents": [["role": "user", "parts": [["text": request.text]]]],
                "generationConfig": ["thinkingConfig": ["thinkingLevel": "MINIMAL"]]
            ]
            let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent?alt=sse")!
            var http = try HTTP.request(url: url, body: body)
            http.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            http.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            try Task.checkCancellation()
            try await HTTP.stream(http, session: session, format: .gemini, into: continuation)
        }
    }

    static func failure(status: Int, body: Data) -> EngineError {
        switch status {
        case 400:
            let response = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let error = response?["error"] as? [String: Any]
            let details = error?["details"] as? [[String: Any]]
            if details?.contains(where: { $0["reason"] as? String == "API_KEY_INVALID" }) == true { return .unauthorized }
            return .invalidResponse("Gemini rejected this request. Check your model access or try shorter text.")
        case 401: return .unauthorized
        case 402: return .billingRequired
        case 403: return .accessDenied
        case 408, 504: return .timeout
        case 429: return .rateLimited
        default: return .network("HTTP \(status)")
        }
    }

    static func event(_ json: [String: Any]) throws -> (text: String, finished: Bool) {
        if let error = json["error"] as? [String: Any] {
            guard let code = error["code"] as? Int else { throw EngineError.incomplete }
            throw failure(status: code, body: Data())
        }
        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String, reason != "BLOCK_REASON_UNSPECIFIED" {
            throw EngineError.contentBlocked
        }
        guard let candidates = json["candidates"] as? [[String: Any]], let candidate = candidates.first else {
            // Separate usage metadata is allowed, but cannot finish a translation.
            if json["usageMetadata"] != nil, json["candidates"] == nil { return ("", false) }
            throw EngineError.incomplete
        }
        guard candidates.count == 1, (candidate["index"] as? Int ?? 0) == 0 else { throw EngineError.incomplete }
        let reason = candidate["finishReason"] as? String
        switch reason {
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": throw EngineError.contentBlocked
        case nil, "STOP", "FINISH_REASON_UNSPECIFIED": break
        default: throw EngineError.incomplete
        }

        var text = ""
        if let content = candidate["content"] as? [String: Any], let parts = content["parts"] as? [[String: Any]] {
            for part in parts {
                if part["thought"] as? Bool == true { continue }
                guard let piece = part["text"] as? String else { throw EngineError.incomplete }
                text += piece
            }
        } else if candidate["content"] != nil || reason != "STOP" {
            throw EngineError.incomplete
        }
        return (text, reason == "STOP")
    }
}
