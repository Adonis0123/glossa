import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import Observation

@MainActor
protocol PinHosting: AnyObject {
    func pinChanged(_ pin: PinModel)
    func close(_ pin: PinModel, keeping: Bool)
    func setClickThrough(_ passes: Bool, for pin: PinModel)
    // WHY: Pixels per point where the pin is. Moving by one pixel depends on the display.
    func scale(for pin: PinModel) -> CGFloat
    var screens: [PinScreen] { get }
    // WHY: Only the pins the user can see, so a drag never snaps to something invisible.
    func otherFrames(excluding pin: PinModel) -> [CGRect]
}

@MainActor
@Observable
final class PinModel {
    // WHY: Slow work belongs to the pin, never to the frozen screen. Moving, zooming and copying the image stay available.
    enum Reading: Equatable {
        case none
        case reading(isSlow: Bool)
        case text
        case empty
        case translating(done: Int, total: Int)
        case translated
        case failed(String)

        var showsText: Bool { self == .text || self == .translated }
    }

    let id: UUID
    @ObservationIgnored let artwork: PinArtwork
    // WHY: Annotations use the global points of the original capture. Moving the pin must not move this rectangle.
    @ObservationIgnored let home: CGRect
    @ObservationIgnored let clipboardChange: Int?
    @ObservationIgnored let services: SnipServices
    @ObservationIgnored weak var host: (any PinHosting)?
    // WHY: Pinned exactly where it was captured, so it may stay over the menu bar or the Dock.
    @ObservationIgnored var isInPlace = false
    // WHY: Comes from a private category of the clipboard library. Its contents never reach an engine.
    @ObservationIgnored var isPrivate = false
    static var privateNotice: String { UIStrings.text("Items in a private category are never sent", "私密分类里的内容不会发给引擎") }

    @ObservationIgnored private(set) var item: PinnedItem
    @ObservationIgnored var geometry: PinGeometry { didSet { item.placement = geometry.placement } }
    @ObservationIgnored private(set) var editor: (any AnnotationEditing)?
    private(set) var isEditing = false
    private(set) var reading = Reading.none
    var showsOriginal = false { didSet { if oldValue != showsOriginal { changed() } } }

    @ObservationIgnored private(set) var pieces: [TextPiece] = []
    @ObservationIgnored private(set) var translation: ImageTranslation?
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored private var retryAction: (@MainActor () -> Void)?
    // WHY: Only the text layer on screen knows the selection.
    @ObservationIgnored var selectedText: @MainActor () -> String = { "" }
    @ObservationIgnored var selectAllText: @MainActor () -> Void = {}
    @ObservationIgnored var useSample: @MainActor () -> Void = {}
    @ObservationIgnored private(set) lazy var words = PinWords(self)

    init(_ item: PinnedItem, styled: NSAttributedString? = nil, clipboardChange: Int? = nil, services: SnipServices) {
        id = item.id
        self.item = item
        self.services = services
        self.clipboardChange = clipboardChange
        artwork = PinArtwork(item.content, styled: styled)
        home = item.document.viewport
        geometry = PinGeometry(content: item.document.viewport.size, placement: item.placement)
    }

    var isHidden: Bool {
        get { item.isHidden }
        set { item.isHidden = newValue }
    }
    var passesClicksThrough: Bool { geometry.placement.passesClicksThrough }
    var isLocked: Bool { geometry.placement.isLocked }
    var isFlushRim: Bool { geometry.placement.isFlushRim }
    // WHY: A pin that ignores the mouse must not cover the menu bar, or its clicks would look lost there.
    var needsRaisedLevel: Bool { !passesClicksThrough && geometry.overlapsSystemBars(of: host?.screens ?? []) }
    var translatedImage: CGImage? { showsOriginal ? nil : translation?.rendered }

    private func changed() { host?.pinChanged(self) }

    // WHY: The text mode and a translation bring their own words. A small, ignored or hidden pin has none to offer, and an armed tool owns the pointer.
    var offersWords: Bool {
        guard case .image = artwork.content, reading == .none, !geometry.placement.isThumbnail, !passesClicksThrough, !isHidden else { return false }
        return !isEditing || editor?.hasTool != true && editor?.isEditingText != true
    }

    func remember(_ words: TextSelectionMap) { item.ambientText = words }

    @ObservationIgnored private var cachedBase: CGImage?
    @ObservationIgnored private var inked: (nodes: [AnnotationNode], image: CGImage)?

    var base: CGImage? {
        if cachedBase == nil { cachedBase = artwork.pixels(size: home.size) }
        return cachedBase
    }

    // WHY: Card colours follow the theme and appearance, so their pixels do too.
    func forgetCardPixels() {
        guard artwork.isCard else { return }
        cachedBase = nil
        inked = nil
    }

    // WHY: A word the user masked must not come back through a copy, the loupe or an engine. Only drawing may use `base`.
    var sampledImage: CGImage? {
        if item.document.nodes.isEmpty { return base }
        return inked.flatMap { $0.nodes == item.document.nodes ? $0.image : nil }
    }

    func inkedImage() async -> CGImage? {
        if let sampledImage { return sampledImage }
        guard let base else { return nil }
        var document = item.document
        document.viewport = home
        let nodes = document.nodes
        guard let image = await services.renderer.flatten(document, over: base, frame: home) else { return nil }
        if nodes == item.document.nodes { inked = (nodes, image) }
        return image
    }

    // WHY: Text boxes are measured in the turned picture, which swaps width and height.
    var pixelSize: CGSize {
        guard let base else { return home.size }
        return geometry.isSideways ? CGSize(width: base.height, height: base.width) : CGSize(width: base.width, height: base.height)
    }

    // WHY: Mixed-scale crops rasterize at the finest touched display scale, so half-point edges stay exact even when center sits on 1x.
    var contentScale: CGFloat {
        guard case .image(let image) = artwork.content, home.width > 0, home.height > 0 else { return 1 }
        return max((CGFloat(image.width) / home.width).rounded(), (CGFloat(image.height) / home.height).rounded(), 1)
    }

    // WHY: Pixels per point of every picture this pin hands out. A card is always drawn at its own density, whatever display it is on.
    var exportScale: CGFloat { artwork.isCard ? PinArtwork.cardScale : contentScale }

    // WHY: Text is read from the turned picture, so the masks turn with it. Everything else is already part of those pixels.
    private var masks: AnnotationDocument {
        let turn = CGAffineTransform(translationX: -home.midX, y: -home.midY).concatenating(geometry.orientation)
        var document = AnnotationDocument(viewport: home.applying(turn))
        document.nodes = item.document.nodes.compactMap { node in
            // WHY: Vision can read through a weak mosaic or blur, so every kind of cover is sealed, not only the solid one.
            guard node.coversWords else { return nil }
            var node = node
            switch node.shape {
            case .redact(.rect(let rect), let kind): node.shape = .redact(.rect(rect.applying(turn)), kind)
            case .redact(.brush(let points, let width), let kind): node.shape = .redact(.brush(points: points.map { $0.applying(turn) }, width: width), kind)
            // WHY: The picture already shows the fill. Painted again, it would bury what was drawn on top of it, so only its place counts.
            case .rectangle(let rect, let radius): (node.shape, node.style.color.alpha) = (.rectangle(rect.applying(turn), cornerRadius: radius), 0)
            case .ellipse(let rect): (node.shape, node.style.color.alpha) = (.ellipse(rect.applying(turn)), 0)
            default: return nil
            }
            return node
        }
        return document
    }

    func visibleImage() async -> CGImage? {
        let orientation = geometry.orientation
        guard let image = await inkedImage() else { return nil }
        return await PinArtwork.oriented(image, by: orientation)
    }

    // WHY: On screen a pin keeps its size, so notes stay beside their numbers there. A picture that leaves has room for them below.
    private func exportedImage() async -> CGImage? {
        var document = item.document
        document.viewport = home
        let orientation = geometry.orientation, width = geometry.isSideways ? home.height : home.width
        guard let base, document.nodes.contains(where: { !$0.note.isEmpty }) else { return await visibleImage() }
        guard let image = await services.renderer.flatten(Canvas.withoutNotes(document), over: base, frame: home),
              let turned = await PinArtwork.oriented(image, by: orientation) else { return nil }
        // WHY: A note the user covered on the pin leaves neither below the picture nor beside its number.
        guard let captions = Captions(Canvas.legible(document), width: width) else { return turned }
        return await captions.printed(below: turned, scale: CGFloat(turned.width) / width)
    }

    // WHY: One entry point for keys, the menu and the toolbar, so they cannot behave differently.
    @discardableResult
    func perform(_ command: PinCommand, at point: CGPoint? = nil) -> Task<Void, Never>? {
        if isLocked, command.isBlockedWhenLocked { return nil }
        let anchor = point ?? geometry.placement.center
        switch command {
        case .escape: escape()
        case .close: host?.close(self, keeping: true)
        case .destroy: host?.close(self, keeping: false)
        case .annotate: annotate()
        case .selectText: readText()
        case .translate: translate()
        case .copy: return copy()
        case .copyAll: services.exporter.copy(transcript, isPrivate: isPrivate)
        case .copyImage:
            let claim = services.exporter.claimClipboard(), scale = Double(exportScale), isPrivate = isPrivate
            return export { $0.exporter.copy($1, claim: claim, scale: scale, isPrivate: isPrivate) }
        case .copyColor: useSample()
        case .selectAll: if reading.showsText { selectAllText() } else { words.selectAll() }
        case .save:
            let scale = Double(exportScale)
            return export { await $0.exporter.save($1, scale: scale) }
        case .quickSave:
            let scale = Double(exportScale)
            return export { await $0.exporter.quickSave($1, scale: scale) }
        case .zoomIn: change { $0.zoom(by: 1.25, around: anchor) }
        case .zoomOut: change { $0.zoom(by: 0.8, around: anchor) }
        case .fade(let step): setOpacity(geometry.placement.opacity + step)
        case .reset: change {
            $0.zoom(by: 1 / $0.placement.zoom, around: anchor)
            $0.placement.opacity = 1
        }
        case .turn(let quarters): reorient { $0.turn(by: quarters) }
        case .flip(let horizontally): reorient { $0.flip(horizontally: horizontally) }
        case .nudge(let dx, let dy):
            let scale = host?.scale(for: self) ?? 1
            change { $0.move(dx: dx / scale, dy: dy / scale) }
        // WHY: Only the window that shows the loupe can follow the pointer.
        case .movePointer: break
        case .thumbnail: toggleThumbnail(at: anchor)
        case .clickThrough: host?.setClickThrough(!passesClicksThrough, for: self)
        case .lock: if !isEditing { change { $0.placement.isLocked.toggle() } }
        case .flushRim: if !isEditing { change { $0.placement.isFlushRim.toggle() } }
        }
        return nil
    }

    func change(_ body: (inout PinGeometry) -> Void) {
        var next = geometry
        body(&next)
        guard next != geometry else { return }
        geometry = next
        changed()
    }

    // WHY: Text was read from the picture as it was turned. Its boxes no longer match after another turn.
    private func reorient(_ body: (inout PinGeometry) -> Void) {
        guard !isEditing else { return }
        stopReading()
        change(body)
    }

    private func toggleThumbnail(at point: CGPoint) {
        endEditing()
        stopReading()
        words.clear()
        change { $0.toggleThumbnail(at: point) }
    }

    func setOpacity(_ value: Double) {
        guard !isLocked else { return }
        let range = PinnedItem.Placement.opacityRange
        change { $0.placement.opacity = min(max(value, range.lowerBound), range.upperBound) }
    }

    // WHY: One press leaves one level: selected words, words being typed, a shape, a tool, the bar, and at last the pin.
    private func escape() {
        if words.selection != nil {
            words.clear()
        } else if isEditing, let editor {
            if !(editor.isEditingText ? editor.escape() : editor.stepBack()) { endEditing() }
        } else if reading != .none {
            stopReading()
        } else if !isLocked {
            perform(.close)
        }
    }

    // WHY: All the text that belongs to the picture in front. A translated pin lays out only its translation, so the original comes from the document.
    private var transcript: String {
        guard reading == .translated else { return pieces.map(\.text).joined(separator: "\n") }
        return (showsOriginal ? translation?.originalText : translation?.translatedText) ?? ""
    }

    // WHY: The string behind a text card still holds the words a cover hides. Such a card can only be copied as the picture it shows.
    var copiesText: Bool {
        if reading.showsText || words.selection != nil { return true }
        return switch artwork.content {
        case .image: false
        case .color: true
        case .text: !item.document.nodes.contains(where: \.coversWords)
        }
    }

    private func copy() -> Task<Void, Never>? {
        if isEditing { editor?.commitForOutput() }
        // WHY: Read after the commit above. A mask that was still being dragged has now taken its words away.
        let picked = words.selectedText
        if !picked.isEmpty {
            services.exporter.copy(picked, isPrivate: isPrivate)
            return nil
        }
        guard copiesText else { return perform(.copyImage) }
        if reading.showsText {
            let selected = selectedText()
            services.exporter.copy(selected.isEmpty ? transcript : selected, isPrivate: isPrivate)
            return nil
        }
        switch artwork.content {
        case .image: break
        case .text(let text): services.exporter.copy(text, isPrivate: isPrivate)
        case .color(let color): services.exporter.copy(PinColorText.string(color), isPrivate: isPrivate)
        }
        return nil
    }

    func translateWords() {
        if isEditing { editor?.commitForOutput() }
        let picked = words.selectedText, area = words.rects(in: geometry.fullFrame).reduce(CGRect.null) { $0.union($1) }
        guard !picked.isEmpty, !area.isNull else { return }
        guard !isPrivate else { return show(.failed(Self.privateNotice)) }
        services.translateText(picked, CGPoint(x: area.midX, y: area.maxY))
    }

    // WHY: True means the pen took the colour. The clipboard then keeps what the user copied before.
    func take(_ sample: PixelSample, as text: String) -> Bool {
        if isEditing, editor?.setActivePenColor(sample.sRGB) == true { return true }
        services.exporter.copy(text, isPrivate: isPrivate)
        return false
    }

    private func export(_ body: @escaping @MainActor (SnipServices, CGImage) async -> Void) -> Task<Void, Never> {
        if isEditing { editor?.commitForOutput() }
        // WHY: While a translation is showing, the picture in front is the translated one.
        let shown = reading == .translated ? translatedImage : nil
        return Task { [services] in
            let image = if let shown { shown } else { await exportedImage() }
            guard let image else { return Diagnostics.log.error("pin: image could not be rendered") }
            await body(services, image)
        }
    }

    // WHY: AppKit cannot mirror a hosted view, so ink on a turned pin would land elsewhere. The pin stands upright while it is edited.
    @ObservationIgnored private var turned: PinnedItem.Placement?

    private func annotate() {
        guard !isEditing else { return endEditing() }
        guard !geometry.placement.isThumbnail, !passesClicksThrough, let base else { return }
        stopReading()
        if let editor {
            editor.source = EditorSource(image: base, frame: home)
        } else {
            var outputs: [SnipOutput] = [.copy, .save]
            if case .color = artwork.content {} else { outputs.append(.text(.translate)) }
            let editor = services.makeEditor(EditorSource(image: base, frame: home), item.document, outputs)
            editor.onChange = { [weak self] document in
                guard let self, item.document.nodes != document.nodes else { return }
                item.document.nodes = document.nodes
                words.documentChanged()
            }
            (editor as? AnnotateEditor)?.onClose = { [weak self] in self?.endEditing() }
            editor.onOutput = { [weak self] in self?.deliver($0) }
            // WHY: The editor is kept with the pin, so its undo steps survive leaving and coming back.
            self.editor = editor
        }
        turned = geometry.placement
        geometry.placement.quarterTurns = 0
        geometry.placement.flippedHorizontally = false
        geometry.placement.flippedVertically = false
        isEditing = true
        changed()
        if !isWatchingTool { watchTool() }
    }

    @ObservationIgnored private var isWatchingTool = false

    // WHY: A tool is armed from its own window, which tells nobody. From then on a drag draws, so selected words must let go.
    private func watchTool() {
        isWatchingTool = false
        guard isEditing, let editor else { return }
        isWatchingTool = true
        let isBusy = withObservationTracking { editor.hasTool || editor.isEditingText } onChange: { [weak self] in
            Task { @MainActor in self?.watchTool() }
        }
        if isBusy { words.clear() }
        words.changed()
    }

    private func deliver(_ output: SnipOutput) {
        editor?.commitForOutput()
        switch output {
        // WHY: A pin does not offer the hand-off to an AI, and the picture alone is the closest thing it has.
        case .copy, .agent:
            perform(.copyImage)
            endEditing()
        case .save: perform(.save)
        case .quickSave: perform(.quickSave)
        case .pin: endEditing()
        case .text(let purpose):
            endEditing()
            perform(purpose == .translate ? .translate : .selectText)
        }
    }

    func endEditing() {
        guard isEditing else { return }
        editor?.commitForOutput()
        isEditing = false
        if let turned {
            geometry.placement.quarterTurns = turned.quarterTurns
            geometry.placement.flippedHorizontally = turned.flippedHorizontally
            geometry.placement.flippedVertically = turned.flippedVertically
        }
        turned = nil
        changed()
    }

    static let slowAfter: Duration = .milliseconds(1500)

    private func readText() {
        guard begin({ [weak self] in self?.readText() }) else { return }
        let masks = masks
        job = Task {
            do {
                guard let image = await visibleImage() else { throw CocoaError(.fileReadCorruptFile) }
                guard case .lines(let lines) = try await services.text.perform(.selectText, on: image, annotations: masks) else { return }
                let blocks = await Self.paragraphs(in: lines)
                guard !Task.isCancelled else { return }
                pieces = TextPiece.lines(of: blocks)
                show(pieces.isEmpty ? .empty : .text)
            } catch {
                guard !Task.isCancelled else { return }
                show(Self.isEmpty(error) ? .empty : .failed(UIStrings.Image.readFailed))
            }
        }
    }

    // WHY: The one path on a pin that can contact an engine. It runs only from the Translate command.
    private func translate() {
        if case .color = artwork.content { return }
        guard !isPrivate else { return show(.failed(Self.privateNotice)) }
        guard begin({ [weak self] in self?.retryTranslation() }) else { return }
        let masks = masks
        job = Task {
            let result: SnipTextResult?
            if let image = await visibleImage() {
                result = try? await services.text.perform(.translate, on: image, annotations: masks)
            } else {
                result = nil
            }
            guard !Task.isCancelled else { return }
            guard case .translation(let document) = result else { return show(.failed(UIStrings.Image.readFailed)) }
            translation = document
            document.startIfNeeded()
            follow(document)
        }
    }

    private func retryTranslation() {
        guard let translation, !translation.isClosed else { return translate() }
        show(.reading(isSlow: false))
        translation.retry()
        // WHY: The document is still being followed. A second follower would double every update.
        mirror(translation)
    }

    func retry() { retryAction?() }

    private func begin(_ retry: @escaping @MainActor () -> Void) -> Bool {
        guard !geometry.placement.isThumbnail else { return false }
        endEditing()
        stopReading()
        words.clear()
        retryAction = retry
        show(.reading(isSlow: false))
        return true
    }

    @ObservationIgnored private var slowTimer: Task<Void, Never>?

    private func show(_ next: Reading) {
        guard reading != next else { return }
        reading = next
        slowTimer?.cancel()
        if next == .reading(isSlow: false) {
            slowTimer = Task { [weak self] in
                do { try await Task.sleep(for: Self.slowAfter) } catch { return }
                if self?.reading == .reading(isSlow: false) { self?.show(.reading(isSlow: true)) }
            }
        }
        changed()
    }

    func stopReading() {
        job?.cancel()
        job = nil
        translation?.close()
        translation = nil
        retryAction = nil
        pieces = []
        showsOriginal = false
        show(.none)
    }

    private func follow(_ document: ImageTranslation) {
        guard document === translation, !document.isClosed else { return }
        withObservationTracking { mirror(document) } onChange: { [weak self, weak document] in
            Task { @MainActor in if let document { self?.follow(document) } }
        }
    }

    private func mirror(_ document: ImageTranslation) {
        let hasPicture = document.rendered != nil, total = document.blocks.count
        let next: Reading = switch document.phase {
        case .reading, .selectable, .paused: reading == .reading(isSlow: true) ? reading : .reading(isSlow: false)
        case .translating: .translating(done: total - document.pendingCount, total: total)
        case .noText: .empty
        case .done where hasPicture && !document.painting: .translated
        case .done: document.painting ? .translating(done: total, total: total) : .failed(UIStrings.Image.paintFailed)
        case .problem(let problem):
            .failed(document.failedCount > 0 && document.failedCount < total ? UIStrings.Image.failed(document.failedCount, of: total) : problem.message)
        }
        let placed = document.placedTexts.flatMap(\.pieces), isNewText = placed != pieces
        pieces = placed
        if reading == next { if isNewText { changed() } } else { show(next) }
    }

    private static func isEmpty(_ error: any Error) -> Bool { if case CaptureError.noText = error { true } else { false } }

    @concurrent
    nonisolated private static func paragraphs(in lines: [RecognizedLine]) async -> [ImageTextBlock] { ImageTextBlocks.blocks(from: lines) }

    #if DEBUG
    func preview(_ reading: Reading) { self.reading = reading }
    #endif
}
