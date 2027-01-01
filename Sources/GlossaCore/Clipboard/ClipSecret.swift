import Foundation

// WHY: Only shapes that are published and hardly ever mean anything else. Guessing by randomness would hide ordinary hashes and file names.
public enum ClipSecret {
    // WHY: A huge log must not hold up the main thread. A key sits in the first part of anything a person copies for its key.
    private static let searchedCharacters = 1_000_000

    private static let pattern = try! NSRegularExpression(pattern: [
        #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----"#,
        #"\beyJ[\w-]{8,}\.eyJ[\w-]{8,}\.[\w-]{16,}"#,
        #"\bsk-(?:ant|proj|svcacct|admin|or)-[\w-]{20,}"#,
        // WHY: Style sheets have long names that start with sk- too. Only a key has a long run without a dash.
        #"\bsk-(?=[A-Za-z]*[0-9])[A-Za-z0-9]{20,}"#,
        #"\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}"#,
        #"\bgh[opsur]_[A-Za-z0-9]{36,}"#, #"\bgithub_pat_\w{22,}"#, #"\bglpat-[\w-]{20,}"#,
        #"\bxox[abeoprs]-[A-Za-z0-9-]{10,}"#, #"\bxapp-[A-Za-z0-9-]{20,}"#,
        #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#, #"\bAIza[\w-]{35}"#, #"\bya29\.[\w-]{20,}"#,
        #"\bnpm_[A-Za-z0-9]{36}"#, #"\bpypi-[\w-]{50,}"#, #"\bhf_[A-Za-z0-9]{30,}"#, #"\bSG\.[\w-]{16,}\.[\w-]{16,}"#,
    ].joined(separator: "|"))

    public static func isLikely(_ text: String) -> Bool {
        if text.utf8.count <= 64 {
            let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        }
        let range = NSRange(location: 0, length: min((text as NSString).length, searchedCharacters))
        return pattern.firstMatch(in: text, range: range) != nil
    }
}
