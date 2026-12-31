import CoreGraphics
import GlossaCore

enum SnipTextResult {
    case lines([RecognizedLine])
    case translation(ImageTranslation)
}

@MainActor
final class SnipTextLocal: SnipTextServing {
    private let reader: any ImageTextReading
    private let makeDocument: @MainActor (SnipTextCrop, ImagePurpose) -> ImageTranslation

    init(reader: any ImageTextReading, makeDocument: @escaping @MainActor (SnipTextCrop, ImagePurpose) -> ImageTranslation) {
        self.reader = reader
        self.makeDocument = makeDocument
    }

    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        try Task.checkCancellation()
        let lines = try await CopyToast.whileReading { [reader] in try await reader.lines(in: image) }
        try Task.checkCancellation()
        return lines
    }

    func document(for crop: SnipTextCrop, purpose: ImagePurpose) -> ImageTranslation {
        makeDocument(crop, purpose)
    }
}

extension SnipTextServing {
    // WHY: A frozen read belongs to one display as it was. Ink or a composite crop invalidates both its words and geometry.
    func head(for crop: ScreenCrop, annotations: AnnotationDocument, frozen: FrozenText?) -> CaptureHead? {
        guard annotations.nodes.isEmpty, let frozen, let screen = crop.singleScreen, let pixels = screen.pixelRect(for: crop.frame) else {
            frozen?.cancel()
            return nil
        }
        return CaptureHead(reader: frozen.reader(for: screen.displayID, region: pixels, direct: DirectReader(self)))
    }

    // WHY: A pin keeps editable, unredacted pixels. Its annotations must accompany those pixels on every text path.
    func lines(in image: CGImage, annotations: AnnotationDocument) async throws -> [RecognizedLine] {
        guard !annotations.nodes.isEmpty else { return try await lines(in: image) }
        return try await SnipTextCrop.read(image, annotations: annotations, reader: DirectReader(self))
    }

    func perform(_ purpose: ImagePurpose, on image: CGImage, annotations: AnnotationDocument) async throws -> SnipTextResult {
        switch purpose {
        case .selectText:
            return .lines(try await lines(in: image, annotations: annotations))
        case .translate:
            let shown = try await SnipTextCrop.sealed(image, annotations: annotations)
            try Task.checkCancellation()
            return .translation(document(for: shown, purpose: .translate))
        }
    }
}

@MainActor
private final class DirectReader: ImageTextReading {
    let service: any SnipTextServing
    init(_ service: any SnipTextServing) { self.service = service }
    func lines(in image: CGImage) async throws -> [RecognizedLine] { try await service.lines(in: image) }
}
