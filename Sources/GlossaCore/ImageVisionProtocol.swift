import CoreGraphics
import Foundation

public struct ImagePayload: Sendable, Equatable {
    public let data: Data
    public let mimeType: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(data: Data, mimeType: String, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var dataURL: String {
        "data:\(mimeType);base64,\(data.base64EncodedString())"
    }
}

public struct ImageParagraphInput: Sendable, Equatable {
    public let index: Int
    public let ocrText: String
    public let bounds: CGRect
    public let sourceLanguage: Locale.Language?
    public let targetLanguage: Locale.Language
    public let isSourceCorrected: Bool

    public init(
        index: Int,
        ocrText: String,
        bounds: CGRect,
        sourceLanguage: Locale.Language? = nil,
        targetLanguage: Locale.Language,
        isSourceCorrected: Bool = false
    ) {
        self.index = index
        self.ocrText = ocrText
        self.bounds = bounds
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.isSourceCorrected = isSourceCorrected
    }
}

public struct ImageParagraphTranslation: Sendable, Equatable {
    public let index: Int
    public let correctedSourceText: String?
    public let translatedText: String

    public init(index: Int, correctedSourceText: String?, translatedText: String) {
        self.index = index
        self.correctedSourceText = correctedSourceText
        self.translatedText = translatedText
    }
}

public protocol ImageTranslationEngine: TranslationEngine {
    var supportsImageInput: Bool { get }
    func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation]
}

public enum ImageVisionProtocol {
    public static let maxResponseBytes = 256 * 1024

    public static func systemPrompt() -> String {
        "You are a precise multimodal image translator. " +
        "You will receive an image and a JSON list of OCR-detected text regions, each with an index, " +
        "normalized 0-1000 bounding box [ymin, xmin, ymax, xmax], draft OCR text, target language, " +
        "optional source language, and optional userEdited flag. " +
        "For each region index, inspect the actual text visible in that region of the image to fix OCR typos, " +
        "broken words, or missing words/lines (if userEdited is true, keep the provided text as source while still " +
        "using the image for context). If source language is provided, treat the text as that language. " +
        "Then translate each region accurately and naturally into its target language. " +
        "Return ONLY valid JSON in the exact format " +
        "{\"paragraphs\":[{\"index\":0,\"source\":\"...\",\"translation\":\"...\"}]} " +
        "with no markdown code fences, commentary, or extra keys. " +
        "Keep non-translatable codes, numbers, and URLs unchanged."
    }

    public static func promptLanguageLabel(_ target: Locale.Language) -> String {
        var parts = [target.languageCode?.identifier ?? target.minimalIdentifier]
        if target.languageCode == .chinese, let script = target.script?.identifier { parts.append(script) }
        if let region = target.region?.identifier { parts.append(region) }
        let id = parts.joined(separator: "-")
        let name = Locale(identifier: "en").localizedString(forIdentifier: id)
        return name.map { "\($0) (\(id))" } ?? id
    }

    public static func userPrompt(
        paragraphs: [ImageParagraphInput],
        imagePixelWidth: Int,
        imagePixelHeight: Int
    ) throws -> String {
        let width = max(1.0, Double(imagePixelWidth))
        let height = max(1.0, Double(imagePixelHeight))
        var items: [[String: Any]] = []
        items.reserveCapacity(paragraphs.count)

        for paragraph in paragraphs {
            let ymin = normalizeCoord(paragraph.bounds.minY, dimension: height)
            let xmin = normalizeCoord(paragraph.bounds.minX, dimension: width)
            let ymax = normalizeCoord(paragraph.bounds.maxY, dimension: height)
            let xmax = normalizeCoord(paragraph.bounds.maxX, dimension: width)
            var entry: [String: Any] = [
                "index": paragraph.index,
                "box": [ymin, xmin, ymax, xmax],
                "ocr": paragraph.ocrText,
                "target": promptLanguageLabel(paragraph.targetLanguage),
            ]
            if let sourceLanguage = paragraph.sourceLanguage {
                entry["source"] = promptLanguageLabel(sourceLanguage)
            }
            if paragraph.isSourceCorrected {
                entry["userEdited"] = true
            }
            items.append(entry)
        }

        let payloadData = try JSONSerialization.data(withJSONObject: ["paragraphs": items], options: [.sortedKeys])
        let payloadJSON = String(decoding: payloadData, as: UTF8.self)
        return "Translate every listed region in the image and return JSON matching the schema:\n\(payloadJSON)"
    }

    public static func appendBounded(_ buffer: inout String, totalBytes: inout Int, piece: String) throws {
        guard !piece.isEmpty else { return }
        let delta = piece.utf8.count
        guard totalBytes + delta <= maxResponseBytes else {
            throw EngineError.invalidResponse("Image translation response was too large.")
        }
        totalBytes += delta
        buffer.append(piece)
    }

    public static func parseResponse(
        _ rawText: String,
        expected: [ImageParagraphInput]
    ) throws -> [ImageParagraphTranslation] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EngineError.invalidResponse("Image translation response was empty.")
        }
        var expectedByIndex: [Int: ImageParagraphInput] = [:]
        for item in expected { expectedByIndex[item.index] = item }
        if expectedByIndex.isEmpty { return [] }

        let extracted = extractJSONPayload(trimmed)
        guard let root = try? JSONSerialization.jsonObject(with: Data(extracted.utf8)) else {
            throw EngineError.invalidResponse("Could not parse image translation response.")
        }

        let list: [Any]
        if let array = root as? [Any] {
            list = array
        } else if let object = root as? [String: Any],
                  let paragraphs = lookupIgnoreCase(object, key: "paragraphs") as? [Any] {
            list = paragraphs
        } else {
            throw EngineError.invalidResponse("Image translation JSON lacked a paragraphs array.")
        }

        var results: [ImageParagraphTranslation] = []
        var seen = Set<Int>()
        for element in list {
            guard let item = element as? [String: Any],
                  let index = readIndex(item),
                  let input = expectedByIndex[index],
                  seen.insert(index).inserted else { continue }
            guard let translated = readFirstString(item, keys: ["translation", "translated", "translatedText"])?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !translated.isEmpty else { continue }
            let correctedSource: String?
            if input.isSourceCorrected {
                correctedSource = nil
            } else {
                let rawSource = readFirstString(item, keys: ["source", "correctedSource", "original"])?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                correctedSource = rawSource?.isEmpty == false ? rawSource : nil
            }
            results.append(ImageParagraphTranslation(
                index: index,
                correctedSourceText: correctedSource,
                translatedText: translated
            ))
        }

        guard !results.isEmpty else {
            throw EngineError.invalidResponse("Image translation returned no matching paragraphs.")
        }
        return results
    }

    public static let visionUnsupportedMessage = "Selected model does not support image input."

    public static func bodyIndicatesVisionUnsupported(_ data: Data) -> Bool {
        let lower = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        let markers = [
            "image_url", "input_image", "inline_data", "inlinedata",
            "does not support image", "not support image", "support vision",
            "multimodal", "unsupported image", "image input", "invalid_image",
            "unsupported media", "unknown variant `image`", "content type `image",
        ]
        return markers.contains { lower.contains($0) }
    }

    public static func isLikelyVisionUnsupported(_ error: Error) -> Bool {
        guard let engineError = error as? EngineError else { return false }
        switch engineError {
        case .unauthorized, .rateLimited, .billingRequired, .accessDenied,
             .contentBlocked, .timeout, .notConfigured, .languagePackMissing,
             .unsupportedLanguage, .incomplete:
            return false
        case .invalidResponse(let message):
            let lower = message.lowercased()
            let visionParseMessages: Set<String> = [
                visionUnsupportedMessage.lowercased(),
                "image translation response was empty.",
                "could not parse image translation response.",
                "image translation json lacked a paragraphs array.",
                "image translation returned no matching paragraphs.",
            ]
            if visionParseMessages.contains(lower) { return true }
            return bodyIndicatesVisionUnsupported(Data(lower.utf8))
        case .network(let message):
            let upper = message.uppercased()
            if upper.hasPrefix("HTTP 415") { return true }
            if upper.hasPrefix("HTTP 400") || upper.hasPrefix("HTTP 422") {
                return bodyIndicatesVisionUnsupported(Data(message.utf8))
            }
            return false
        }
    }

    private static func normalizeCoord(_ value: Double, dimension: Double) -> Int {
        min(1000, max(0, Int((value / dimension * 1000.0).rounded())))
    }

    private static func extractJSONPayload(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
            if let closing = text.range(of: "```", options: .backwards) {
                text = String(text[..<closing.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")) {
            return text
        }
        if let firstObj = text.firstIndex(of: "{"), let lastObj = text.lastIndex(of: "}"), firstObj < lastObj {
            return String(text[firstObj...lastObj])
        }
        if let firstArr = text.firstIndex(of: "["), let lastArr = text.lastIndex(of: "]"), firstArr < lastArr {
            return String(text[firstArr...lastArr])
        }
        return text
    }

    private static func lookupIgnoreCase(_ dict: [String: Any], key: String) -> Any? {
        for (existing, value) in dict where existing.caseInsensitiveCompare(key) == .orderedSame {
            return value
        }
        return nil
    }

    private static func readIndex(_ dict: [String: Any]) -> Int? {
        guard let raw = lookupIgnoreCase(dict, key: "index") else { return nil }
        if let number = raw as? NSNumber {
            // WHY: Swift bridges every NSNumber to Bool; compare CoreFoundation type IDs to reject JSON booleans only.
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite, let exact = Int(exactly: doubleValue) else { return nil }
            return exact
        }
        if let string = raw as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func readFirstString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = lookupIgnoreCase(dict, key: key) as? String {
                return value
            }
        }
        return nil
    }
}
