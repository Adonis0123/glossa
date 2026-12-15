import ApplicationServices
import Foundation

public enum FocusInspector {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    // WHY: A settable value can control a widget without accepting typed text.
    static let nonTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXSlider", "AXIncrementor", "AXPopUpButton",
        "AXMenuButton", "AXDisclosureTriangle", "AXColorWell", "AXList", "AXTable", "AXOutline",
        "AXScrollArea", "AXWebArea", "AXImage", "AXWindow", "AXTabGroup", "AXSplitter",
    ]

    /// What we could read about the focused element. Nil fields could not be read.
    public struct Facts: Sendable, Equatable {
        public var role: String?
        public var subrole: String?
        /// Web content inside a contenteditable region exposes `AXEditableAncestor`.
        public var hasEditableAncestor: Bool
        public var isValueSettable: Bool?

        public init(role: String?, subrole: String? = nil, hasEditableAncestor: Bool = false, isValueSettable: Bool? = nil) {
            self.role = role
            self.subrole = subrole
            self.hasEditableAncestor = hasEditableAncestor
            self.isValueSettable = isValueSettable
        }
    }

    // WHY: When the focused element or its role is missing, let typing through.
    public static func isEditable(_ facts: Facts?) -> Bool {
        guard let facts, let role = facts.role else { return true }
        if textRoles.contains(role) || facts.subrole == "AXSecureTextField" || facts.hasEditableAncestor { return true }
        if nonTextRoles.contains(role) { return false }
        return facts.isValueSettable ?? false
    }

    public static func isFocusedElementEditable() -> Bool {
        isEditable(focusedFacts())
    }

    static func focusedFacts() -> Facts? {
        guard let element = AX.focusedElement() else { return nil }
        return Facts(
            role: AX.string(element, kAXRoleAttribute),
            subrole: AX.string(element, kAXSubroleAttribute),
            hasEditableAncestor: AX.value(element, "AXEditableAncestor") != nil,
            isValueSettable: AX.isSettable(element, kAXValueAttribute)
        )
    }
}
