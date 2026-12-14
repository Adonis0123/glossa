import Testing
@testable import GlossaCapture

private typealias Facts = FocusInspector.Facts

@Test(arguments: ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"])
func textRolesAreEditable(role: String) {
    #expect(FocusInspector.isEditable(Facts(role: role, isValueSettable: false)))
}

@Test func secureTextFieldIsEditable() {
    #expect(FocusInspector.isEditable(Facts(role: "AXTextField", subrole: "AXSecureTextField")))
}

@Test func contentEditableInsideAWebAreaIsEditable() {
    #expect(FocusInspector.isEditable(Facts(role: "AXGroup", hasEditableAncestor: true)))
    #expect(FocusInspector.isEditable(Facts(role: "AXWebArea", hasEditableAncestor: true)))
}

@Test(arguments: ["AXWebArea", "AXButton", "AXList", "AXTable", "AXOutline", "AXCheckBox", "AXSlider"])
func readingAndControlRolesAreNotEditable(role: String) {
    #expect(!FocusInspector.isEditable(Facts(role: role, isValueSettable: true)))
}

@Test func unknownRoleWithSettableValueIsEditable() {
    #expect(FocusInspector.isEditable(Facts(role: "AXUnknownCustom", isValueSettable: true)))
}

@Test func unknownRoleWithReadOnlyValueIsNotEditable() {
    #expect(!FocusInspector.isEditable(Facts(role: "AXStaticText", isValueSettable: false)))
    #expect(!FocusInspector.isEditable(Facts(role: "AXGroup", isValueSettable: nil)))
}

@Test func unreadableFocusCountsAsEditable() {
    #expect(FocusInspector.isEditable(nil))
    #expect(FocusInspector.isEditable(Facts(role: nil)))
}
