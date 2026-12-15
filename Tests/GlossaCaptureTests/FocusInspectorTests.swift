import Testing
@testable import GlossaCapture

private typealias Facts = FocusInspector.Facts

@Test func focusThatMightAcceptTypingProtectsTheKeystroke() {
    #expect(FocusInspector.isEditable(nil))
    #expect(FocusInspector.isEditable(Facts(role: nil)))
    #expect(FocusInspector.isEditable(Facts(role: "AXTextField", isValueSettable: false)))
    #expect(FocusInspector.isEditable(Facts(role: "AXGroup", subrole: "AXSecureTextField")))
    #expect(FocusInspector.isEditable(Facts(role: "AXWebArea", hasEditableAncestor: true)))
    #expect(FocusInspector.isEditable(Facts(role: "AXUnknownCustom", isValueSettable: true)))
    #expect(!FocusInspector.isEditable(Facts(role: "AXUnknownCustom", isValueSettable: false)))
}

@Test(arguments: ["AXWebArea", "AXButton", "AXSlider"])
func readingAndControlRolesAreNotEditable(role: String) {
    #expect(!FocusInspector.isEditable(Facts(role: role, isValueSettable: true)))
}
