import Foundation
import GlossaCore

public struct GoogleCloudEngine: TranslationEngine {
    public let kind = EngineKind.googleCloud
    public let displayName = "Google Cloud Translation"
    private let secrets: any SecretStoring
    private let session: URLSession
    public init(secrets: any SecretStoring, session: URLSession = URLSession(configuration: .ephemeral)) { self.secrets = secrets; self.session = session }
    public func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            guard let key = try secrets.secret(for: .googleCloudKey)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { throw EngineError.notConfigured("Enter a Google Cloud Translation key") }
            var body: [String: Any] = ["q": Self.escapeHTML(request.text), "target": Self.code(request.target), "format": "html"]
            if let source = request.source { body["source"] = Self.code(source) }
            var http = try HTTP.request(url: URL(string: "https://translation.googleapis.com/language/translate/v2")!, body: body)
            http.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
            let (data, response) = try await HTTP.data(for: http, session: session)
            try HTTP.validate(response)
            continuation.yield(try Self.parse(data))
        }
    }
    private static func code(_ language: Locale.Language) -> String {
        if language.languageCode == .chinese { return language.script?.identifier == "Hant" ? "zh-TW" : "zh-CN" }
        return language.languageCode?.identifier ?? languageID(language)
    }
    // Explicit HTML contract: escape Source Text before sending, then decode exactly once.
    // https://docs.cloud.google.com/translate/docs/reference/rest/v2/translate
    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    static func parse(_ data: Data) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any], let translations = payload["translations"] as? [[String: Any]],
              let text = translations.first?["translatedText"] as? String else { throw EngineError.invalidResponse("Google didn't return a translation") }
        return decodeEntities(text)
    }
    static func decodeEntities(_ text: String) -> String {
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]
        var result = "", cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor] == "&", let end = text[cursor...].firstIndex(of: ";"), text.distance(from: cursor, to: end) < 32 {
                let name = String(text[text.index(after: cursor)..<end])
                var value = named[name]
                if name.hasPrefix("#") {
                    let hex = name.lowercased().hasPrefix("#x")
                    if let number = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let scalar = UnicodeScalar(number) { value = String(scalar) }
                }
                if let value { result += value; cursor = text.index(after: end); continue }
            }
            result.append(text[cursor]); cursor = text.index(after: cursor)
        }
        return result
    }
}
