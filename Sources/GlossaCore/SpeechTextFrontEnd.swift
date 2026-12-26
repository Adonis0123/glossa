import Foundation

public struct SpeechTextSegment: Equatable, Sendable {
    public let language: String
    public let text: String

    public init(language: String, text: String) {
        self.language = language
        self.text = text
    }
}

public enum SpeechTextFrontEnd {
    private static let zhDigits = Array("零一二三四五六七八九")

    private static let englishTitles: [(String, String)] = [
        ("Dr.", "Doctor"), ("Mr.", "Mister"), ("Mrs.", "Missus"), ("Ms.", "Miz"), ("Prof.", "Professor"),
    ]

    private static let englishMonths: [(String, String)] = [
        ("Jan.", "January"), ("Feb.", "February"), ("Mar.", "March"), ("Apr.", "April"),
        ("Jun.", "June"), ("Jul.", "July"), ("Aug.", "August"), ("Sep.", "September"),
        ("Sept.", "September"), ("Oct.", "October"), ("Nov.", "November"), ("Dec.", "December"),
    ]

    private static let hyphenLinebreak = try! NSRegularExpression(pattern: #"([A-Za-z]{2,})-\s*\n\s*([A-Za-z]{2,})"#)
    private static let multiNewline = try! NSRegularExpression(pattern: #"\n{2,}"#)
    private static let singleNewline = try! NSRegularExpression(pattern: #"[ \t]*\n[ \t]*"#)
    private static let multiSpace = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)
    private static let shortcutRe = try! NSRegularExpression(pattern: #"\b(Shift|Ctrl|Control|Alt|Option|Cmd|Command|Win)\s*\+\s*(F\d{1,2}|[A-Za-z0-9])\b"#)
    private static let semverRe = try! NSRegularExpression(pattern: #"\bv(\d+)\.(\d+)(?:\.(\d+))?\b"#)
    private static let shaRe = try! NSRegularExpression(pattern: #"\bSHA-(\d+)\b"#)
    private static let usdRe = try! NSRegularExpression(pattern: #"\$(\d+(?:,\d{3})*)(?:\.(\d{2}))?\b"#)
    private static let cnyRe = try! NSRegularExpression(pattern: #"[¥￥](\d+(?:,\d{3})*)(?:\.(\d{2}))?\b"#)
    private static let colonNumRe = try! NSRegularExpression(pattern: #"\b(\d{1,2}):(\d{1,2})\b"#)
    private static let time24Re = try! NSRegularExpression(pattern: #"\b([01]?\d|2[0-3]):([0-5]\d)\b"#)
    private static let alphaNumCodeRe = try! NSRegularExpression(pattern: #"\b([A-Z]{2,})-(\d{2,5})\b"#)
    private static let bookingCodeRe = try! NSRegularExpression(pattern: #"\b([A-Z]{4,})(\d{1,4})\b"#)
    private static let seatCodeRe = try! NSRegularExpression(pattern: #"\b(\d{1,2})([A-F])\b"#)
    private static let percentRe = try! NSRegularExpression(pattern: #"\b(\d+(?:\.\d+)?)%"#)
    private static let meridiemRe = try! NSRegularExpression(pattern: #"\b(a\.m\.|p\.m\.)"#, options: .caseInsensitive)
    private static let zhYearRe = try! NSRegularExpression(pattern: #"\b((?:19|20)\d{2})\s*年"#)
    private static let zhProtoCodeRe = try! NSRegularExpression(pattern: #"\b(HTTP|RFC|TCP|UDP|UTF)\s+(\d{3,4})\b"#)
    private static let zhIntRe = try! NSRegularExpression(pattern: #"\b(\d{1,3})\b"#)
    private static let scriptTokenRe = try! NSRegularExpression(pattern: #"[\u4E00-\u9FFF\u3400-\u4DBF]+|[A-Za-z][A-Za-z0-9\-\']*"#)
    private static let strongBoundaryRe = try! NSRegularExpression(pattern: #"(?<=[.!?。！？;；\n])\s*"#)
    private static let clauseBoundaryRe = try! NSRegularExpression(pattern: #"(?<=[,，、:：—])\s*"#)

    public static func normalizedLanguagePrefix(_ tag: String) -> String {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        let lower = cleaned.lowercased()
        if lower.hasPrefix("zh") {
            if lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        return String(lower.split(separator: "-").first ?? Substring(lower))
    }

    public static func cleanOCRLayout(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        result = replace(hyphenLinebreak, in: result) { m, s in substring(m.range(at: 1), in: s) + substring(m.range(at: 2), in: s) }
        result = multiNewline.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: ". ")
        result = singleNewline.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: " ")
        result = multiSpace.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalize(_ text: String, language: String) -> String {
        var result = cleanOCRLayout(text)
        let prefix = normalizedLanguagePrefix(language)
        if prefix == "en" {
            for (abbr, full) in englishTitles {
                if let rx = try? NSRegularExpression(pattern: #"\b"# + NSRegularExpression.escapedPattern(for: abbr)) {
                    result = rx.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: full)
                }
            }
            for (abbr, full) in englishMonths {
                if let rx = try? NSRegularExpression(pattern: #"\b"# + NSRegularExpression.escapedPattern(for: abbr)) {
                    result = rx.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: full)
                }
            }
            result = replace(meridiemRe, in: result) { m, s in
                substring(m.range(at: 1), in: s).lowercased().hasPrefix("a") ? "A M" : "P M"
            }
            result = replace(semverRe, in: result) { m, s in
                let parts = [1, 2, 3].compactMap { idx -> String? in
                    let r = m.range(at: idx)
                    return r.location == NSNotFound ? nil : substring(r, in: s)
                }
                return "version " + parts.joined(separator: " point ")
            }
            result = shaRe.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: "SHA $1")
            result = shortcutRe.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: "$1 plus $2")
            result = replace(usdRe, in: result) { m, s in
                let dollars = substring(m.range(at: 1), in: s).replacingOccurrences(of: ",", with: "")
                let centsRange = m.range(at: 2)
                if centsRange.location != NSNotFound {
                    let centsStr = substring(centsRange, in: s)
                    if let cents = Int(centsStr), cents != 0 {
                        return "\(dollars) dollars and \(cents) cents"
                    }
                }
                return "\(dollars) dollars"
            }
            result = replace(colonNumRe, in: result) { m, s in
                let a = substring(m.range(at: 1), in: s)
                let b = substring(m.range(at: 2), in: s)
                if b.count == 1 { return "\(a) by \(b)" }
                let h = Int(a) ?? 0
                let mn = Int(b) ?? 0
                if mn == 0 { return "\(h) o'clock" }
                if mn < 10 { return "\(h) oh \(mn)" }
                return "\(h) \(mn)"
            }
            result = replace(alphaNumCodeRe, in: result) { m, s in
                let letters = substring(m.range(at: 1), in: s).map(String.init).joined(separator: " ")
                let digits = substring(m.range(at: 2), in: s).map(String.init).joined(separator: " ")
                return "\(letters) \(digits)"
            }
            result = replace(bookingCodeRe, in: result) { m, s in
                let word = substring(m.range(at: 1), in: s).lowercased()
                let cap = word.prefix(1).uppercased() + word.dropFirst()
                return "\(cap) \(substring(m.range(at: 2), in: s))"
            }
            result = seatCodeRe.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: "$1 $2")
            result = percentRe.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: "$1 percent")
        } else if prefix.hasPrefix("zh") {
            result = shortcutRe.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: "$1 加 $2")
            result = replace(zhYearRe, in: result) { m, s in
                spellDigitsZh(substring(m.range(at: 1), in: s)) + "年"
            }
            result = replace(cnyRe, in: result) { m, s in
                let yuanVal = Int(substring(m.range(at: 1), in: s).replacingOccurrences(of: ",", with: "")) ?? 0
                let yuan = numberToZh(yuanVal)
                let fenRange = m.range(at: 2)
                if fenRange.location != NSNotFound {
                    let fen = substring(fenRange, in: s)
                    let trimmed = fen.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
                    if !trimmed.isEmpty { return "\(yuan)点\(spellDigitsZh(trimmed))元" }
                }
                return "\(yuan)元"
            }
            result = replace(time24Re, in: result) { m, s in
                let h = Int(substring(m.range(at: 1), in: s)) ?? 0
                let mn = Int(substring(m.range(at: 2), in: s)) ?? 0
                if mn == 0 { return "\(numberToZh(h))点" }
                if mn < 10 { return "\(numberToZh(h))点零\(numberToZh(mn))分" }
                return "\(numberToZh(h))点\(numberToZh(mn))分"
            }
            result = replace(alphaNumCodeRe, in: result) { m, s in
                let letters = substring(m.range(at: 1), in: s).map(String.init).joined(separator: " ")
                let digits = spellDigitsZh(substring(m.range(at: 2), in: s))
                return "\(letters) \(digits)"
            }
            result = replace(seatCodeRe, in: result) { m, s in
                let num = Int(substring(m.range(at: 1), in: s)) ?? 0
                return "\(numberToZh(num)) \(substring(m.range(at: 2), in: s))"
            }
            result = replace(zhProtoCodeRe, in: result) { m, s in
                "\(substring(m.range(at: 1), in: s)) \(spellDigitsZh(substring(m.range(at: 2), in: s)))"
            }
            result = replace(zhIntRe, in: result) { m, s in
                numberToZh(Int(substring(m.range(at: 1), in: s)) ?? 0)
            }
        }
        result = multiSpace.stringByReplacingMatches(in: result, range: fullRange(result), withTemplate: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func segmentByScript(_ text: String, hostLanguage: String) -> [SpeechTextSegment] {
        let hostPrefix = normalizedLanguagePrefix(hostLanguage)
        guard hostPrefix == "en" || hostPrefix.hasPrefix("zh") else {
            return [SpeechTextSegment(language: hostLanguage, text: text)]
        }
        let zhLang = hostPrefix == "zh-Hant" ? "zh-Hant" : "zh-Hans"
        let nsText = text as NSString
        let matches = scriptTokenRe.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var segments: [(lang: String, text: String)] = []
        var cursor = 0

        func appendGap(_ gap: String) {
            guard !gap.isEmpty else { return }
            if !segments.isEmpty {
                segments[segments.count - 1].text += gap
            } else {
                segments.append((hostPrefix == "en" ? "en-US" : zhLang, gap))
            }
        }

        for m in matches {
            if m.range.location > cursor {
                appendGap(nsText.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            let tok = nsText.substring(with: m.range)
            let isCJK = tok.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
            let lang = isCJK ? zhLang : "en-US"
            if let last = segments.last, last.lang == lang {
                segments[segments.count - 1].text += tok
            } else {
                segments.append((lang, tok))
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < nsText.length {
            appendGap(nsText.substring(from: cursor))
        }
        let cleaned = segments.compactMap { seg -> SpeechTextSegment? in
            let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : SpeechTextSegment(language: seg.lang, text: trimmed)
        }
        return cleaned.isEmpty ? [SpeechTextSegment(language: hostLanguage, text: text)] : cleaned
    }

    public static func chunkForStreaming(
        _ text: String,
        language: String,
        firstMax: Int = 48,
        restMax: Int = 120
    ) -> [String] {
        let prefix = normalizedLanguagePrefix(language)
        let isCJK = prefix.hasPrefix("zh") || prefix == "ja" || prefix == "ko"
        let limitFirst = isCJK ? firstMax : Int(Double(firstMax) * 1.8)
        let limitRest = isCJK ? restMax : Int(Double(restMax) * 2.2)

        let sentences = split(text, using: strongBoundaryRe)
        if sentences.isEmpty { return text.isEmpty ? [] : [text] }

        var chunks: [String] = []
        for sentence in sentences {
            let limit = chunks.isEmpty ? limitFirst : limitRest
            if sentence.count <= limit {
                chunks.append(sentence)
                continue
            }
            let clauses = split(sentence, using: clauseBoundaryRe)
            var buffer = ""
            let sep = isCJK ? "" : " "
            for clause in clauses {
                let currentLimit = chunks.isEmpty ? limitFirst : limitRest
                let candidate = buffer.isEmpty ? clause : (buffer + sep + clause).trimmingCharacters(in: .whitespaces)
                if candidate.count <= currentLimit || buffer.isEmpty {
                    buffer = candidate
                    if chunks.isEmpty && buffer.count >= Int(Double(limitFirst) * 0.55) {
                        chunks.append(buffer)
                        buffer = ""
                    }
                } else {
                    chunks.append(buffer)
                    buffer = clause
                }
            }
            if !buffer.isEmpty { chunks.append(buffer) }
        }
        return chunks.isEmpty ? [text] : chunks
    }

    private static func split(_ text: String, using regex: NSRegularExpression) -> [String] {
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var parts: [String] = []
        var cursor = 0
        for m in matches {
            let len = m.range.location - cursor
            if len > 0 {
                let piece = nsText.substring(with: NSRange(location: cursor, length: len)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { parts.append(piece) }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { parts.append(tail) }
        }
        return parts
    }

    private static func spellDigitsZh(_ digits: String) -> String {
        var out = ""
        for ch in digits {
            if let v = ch.wholeNumberValue, v >= 0 && v <= 9 { out.append(zhDigits[v]) }
        }
        return out
    }

    private static func numberToZh(_ n: Int) -> String {
        if n == 0 { return "零" }
        if n < 10 { return String(zhDigits[n]) }
        if n < 20 { return "十" + (n == 10 ? "" : String(zhDigits[n % 10])) }
        if n < 100 {
            let t = n / 10, o = n % 10
            return "\(zhDigits[t])十" + (o == 0 ? "" : String(zhDigits[o]))
        }
        if n < 1000 {
            let h = n / 100, rem = n % 100
            if rem == 0 { return "\(zhDigits[h])百" }
            if rem < 10 { return "\(zhDigits[h])百零\(zhDigits[rem])" }
            if rem < 20 { return "\(zhDigits[h])百一十" + (rem == 10 ? "" : String(zhDigits[rem % 10])) }
            return "\(zhDigits[h])百\(numberToZh(rem))"
        }
        return spellDigitsZh(String(n))
    }

    private static func fullRange(_ s: String) -> NSRange {
        NSRange(location: 0, length: (s as NSString).length)
    }

    private static func substring(_ range: NSRange, in s: String) -> String {
        guard range.location != NSNotFound else { return "" }
        return (s as NSString).substring(with: range)
    }

    private static func replace(
        _ regex: NSRegularExpression,
        in input: String,
        transform: (NSTextCheckingResult, String) -> String
    ) -> String {
        let matches = regex.matches(in: input, range: fullRange(input))
        guard !matches.isEmpty else { return input }
        let mutable = NSMutableString(string: input)
        for m in matches.reversed() {
            mutable.replaceCharacters(in: m.range, with: transform(m, input))
        }
        return mutable as String
    }
}
