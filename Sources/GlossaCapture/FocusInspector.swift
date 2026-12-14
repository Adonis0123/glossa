import ApplicationServices
import Foundation

/// Answers whether the focused UI element takes typing, so a plain Trigger Key does not swallow a letter.
public enum FocusInspector {
    /// Roles that always take typing.
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Roles whose settable value is not typed text, so a settable value says nothing about typing.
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

    /// Pure role table. Unknown means editable: better to let the user type `t` than to swallow it.
    public static func isEditable(_ facts: Facts?) -> Bool {
        guard let facts, let role = facts.role else { return true }
        if textRoles.contains(role) || facts.subrole == "AXSecureTextField" || facts.hasEditableAncestor { return true }
        if nonTextRoles.contains(role) { return false }
        return facts.isValueSettable ?? false
    }

    /// Reads the system-wide focused element. Blocks for at most the Accessibility messaging timeout.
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
