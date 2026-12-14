import Foundation
import GlossaCore

/// The visible editor survives a stream replacing its output. It never persists a draft.
struct TranslationDraft: Equatable {
    var text = ""
    var source: String?
    var target: String?
    var detected: String?
    var engine: EngineKind

    var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    // Only translate automatically with installed on-device packs. Long pastes and
    // remote engines require an explicit submit to avoid speculative work or uploads.
    var translatesLocally: Bool { engine == .apple && text.utf8.count <= 4096 }

    func destination(detected language: String?) -> String {
        target ?? ((source ?? language)?.hasPrefix("zh") == true ? "en" : "zh-Hans")
    }
}
