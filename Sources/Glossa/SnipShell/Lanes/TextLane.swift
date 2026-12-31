import CoreGraphics
import GlossaCore

@MainActor
enum TextLane {
    static func makeText(reader: any ImageTextReading,
                         document: @escaping @MainActor (SnipTextCrop, ImagePurpose) -> ImageTranslation) -> any SnipTextServing {
        SnipTextLocal(reader: reader, makeDocument: document)
    }
}
