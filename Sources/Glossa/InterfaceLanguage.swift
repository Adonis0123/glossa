import Foundation
import Observation
import Synchronization

enum InterfaceLanguage: String, CaseIterable, Sendable {
    case system, english = "en", simplifiedChinese = "zh-Hans"

    var title: String {
        switch self {
        case .system: UIStrings.text("System", "跟随系统")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    var isChinese: Bool {
        switch self {
        case .english: false
        case .simplifiedChinese: true
        case .system: Locale.preferredLanguages.first?.hasPrefix("zh") == true
        }
    }
}

/// View strings also appear in Sendable error values and engine descriptions.
/// The registrar lets an open SwiftUI window change language without restarting a request.
final class InterfaceLocale: Observable, Sendable {
    static let shared = InterfaceLocale()
    private let registrar = ObservationRegistrar()
    private let choice = Mutex(InterfaceLanguage.system)

    var language: InterfaceLanguage {
        get {
            registrar.access(self, keyPath: \.language)
            return choice.withLock { $0 }
        }
        set {
            registrar.withMutation(of: self, keyPath: \.language) { choice.withLock { $0 = newValue } }
        }
    }
}
