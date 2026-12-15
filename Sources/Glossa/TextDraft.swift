import Foundation
import GlossaCore

// WHY: Streaming a result must not replace the live editor or persist its draft.
struct TranslationDraft: Equatable {
    var text = ""
    var source: String?
    var target: String?
    var detected: String?
    var engine: EngineKind

    var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    // WHY: Long pastes and remote requests need explicit submission to avoid speculative work or uploads.
    var translatesLocally: Bool { engine == .apple && text.utf8.count <= 4096 }

    func destination(detected language: String?) -> String {
        target ?? ((source ?? language)?.hasPrefix("zh") == true ? "en" : "zh-Hans")
    }
}
