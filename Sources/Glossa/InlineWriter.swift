import AppKit
import GlossaCapture
import GlossaCore

struct PasteTarget {
    var appName: String
    var paste: @MainActor (String) async -> WriteResult
}

@MainActor
final class InlineWriter {
    private let controller: TranslationController
    private let shortcuts: CaptureShortcuts
    private let reveal: @MainActor () -> Void
    private let showAgain: @MainActor () -> Void
    private let openEngines: @MainActor () -> Void
    private let toast = WritingToast()
    var onWork: @MainActor (MenuBarEyes.Work) -> Void {
        get { toast.onWork }
        set { toast.onWork = newValue }
    }
    private var task: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var replacement = 0
    // WHY: Memory only, and only the latest one. Glossa keeps no history of what the user wrote.
    private var last: Replacement?
    private var lastDraft: (original: WritingDraft, written: WritingDraft, field: InputField, landed: WritingDraft?)?
    private var settling: Task<Void, Never>?

    init(controller: TranslationController, shortcuts: CaptureShortcuts, reveal: @escaping @MainActor () -> Void,
         showAgain: @escaping @MainActor () -> Void, openEngines: @escaping @MainActor () -> Void) {
        self.controller = controller
        self.shortcuts = shortcuts
        self.reveal = reveal
        self.showAgain = showAgain
        self.openEngines = openEngines
    }

    func compose(at point: CGPoint) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            // WHY: Pressing the shortcut inside the input window returns to the same draft and the same field.
            if NSApp.keyWindow is FloatingPanel {
                return controller.enterText(at: point, pastingInto: controller.pasteTarget)
            }
            // WHY: The input window takes the keyboard, so find the field before it opens.
            open(at: point, for: await InputField.focused())
        }
    }

    func replace(at point: CGPoint) { start(at: point, again: false) }

    // WHY: Picking another engine on the toast should show its answer at once, not on the next message.
    private func retranslate(with engine: EngineKind, at point: CGPoint) {
        controller.chooseWritingEngine(engine)
        start(at: point, again: true)
    }

    private func start(at point: CGPoint, again: Bool) {
        guard task == nil, !DraftWriter.isWriting else { return }
        controller.refreshReadyEngines()
        replacement &+= 1
        settling?.cancel()
        let current = replacement
        // WHY: The user may switch apps before the task starts. The key was meant for this one.
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let task = Task {
            defer { finish(current) }
            // WHY: An open input window holds the keyboard, so the field behind it cannot be read.
            if !again, NSApp.keyWindow is FloatingPanel, let draft = controller.draft {
                return draft.isEmpty ? controller.escape() : controller.translateDraft()
            }
            // WHY: An app that is still building its tree can take two seconds. Show that the key worked.
            let notice = Task {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                toast.show(.working, at: CGRect(origin: point, size: .zero))
            }
            let field = await InputField.focused(waitingFor: app)
            notice.cancel()
            // WHY: The key was meant for the app that was in front. Another app's text must stay as it is.
            guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == app else { return toast.hide() }
            guard let field else { return hint(UIStrings.Writing.unreadable, at: CGRect(origin: point, size: .zero)) }
            await replace(in: field, at: point, again: again)
        }
        self.task = task
        capture = task
        shortcuts.setCapture(task)
    }

    // WHY: A capture or lookup needs Escape and the user's attention. Finishing the replacement later would surprise them.
    func cancelReplacement() {
        guard let capture else { return }
        capture.cancel()
        shortcuts.endCapture(capture)
        self.capture = nil
        task = nil
    }

    private func finish(_ finished: Int) {
        guard finished == replacement, let capture else { return }
        shortcuts.endCapture(capture)
        self.capture = nil
        task = nil
    }

    private func open(at point: CGPoint, for field: InputField?) {
        guard let field, field.acceptsPaste else { return controller.enterText(at: point) }
        controller.enterText(at: point, pastingInto: PasteTarget(appName: field.appName) { [reveal, showAgain] text in
            let result = await FieldWriter.paste(text, into: field, reveal: reveal)
            if result == .refused || result == .failed { showAgain() }
            return result
        })
    }

    private func replace(in field: InputField, at point: CGPoint, again: Bool) async {
        let anchor = await field.frame() ?? CGRect(origin: point, size: .zero)
        if let last, let written = await field.locate(last) {
            // WHY: The user worked on the English. Putting the Chinese back would throw that away.
            guard written.isExact else { return toast.show(.kept(UIStrings.Writing.notRestored, copy: .original(last.original)), at: anchor) }
            guard again else { return await restore(last, in: written.field, wholeField: written.wholeField, at: anchor) }
            return await replace(last.original, in: written.field, wholeField: written.wholeField, at: anchor, point: point, replacing: last.landing?.text ?? last.original)
        }
        switch field.route {
        case .ignore: toast.hide()
        // WHY: The user picked an engine for the message on the toast, not for whatever has focus now.
        case .replace where again: toast.hide()
        case .replace(let text, let wholeField):
            await replace(text, in: field, wholeField: wholeField, at: anchor, point: point)
        case .compose where again && lastDraft?.field.isSameElement(as: field) != true: toast.hide()
        case .compose:
            guard field.facts.isTerminal || field.facts.isWholeMessage, let draft = await DraftWriter.read(field) else {
                return explain(field, at: anchor)
            }
            await replace(draft, in: field, at: anchor, point: point, again: again)
        }
    }

    private func replace(_ text: String, in field: InputField, wholeField: Bool, at anchor: CGRect, point: CGPoint, replacing replaced: String? = nil) async {
        let draft = WritingDraft(pieces: [.text(text)])
        await translate(draft, at: anchor, point: point) { translations in
            let translation = draft.replacingChinese(with: translations).text
            // WHY: Two engines may agree. The field already holds this text.
            guard translation != replaced else { return .written }
            let watch = InputWatch(), result = await FieldWriter.replace(translation, in: field, wholeField: wholeField)
            guard result != .refused else { watch.stop(); return result }
            let made = Replacement(text, with: translation, in: field, wholeField: wholeField, replacing: replaced)
            (last, lastDraft) = (result == .failed ? nil : made, nil)
            settling = Task {
                await watch.settle(field, read: made.landing) { landing in
                    // WHY: A paste reported as failed may still have landed in the editor's own spelling.
                    if last == nil, lastDraft == nil, result == .failed { last = made }
                    if last?.id == made.id { last?.landing = landing }
                }
            }
            return result
        }
    }

    private func replace(_ draft: WritingDraft, in field: InputField, at anchor: CGRect, point: CGPoint, again: Bool) async {
        var original = draft
        if let lastDraft, lastDraft.field.isSameElement(as: field), lastDraft.landed.map({ $0 == draft }) ?? (field.facts.isTerminal ? draft.isSame(as: lastDraft.written) : draft == lastDraft.written), draft.pieces.count == lastDraft.original.pieces.count {
            guard again else {
                let result = await DraftWriter.rewrite(draft, as: lastDraft.original, in: field)
                return finishRestoring(result, original: lastDraft.original.text, at: anchor)
            }
            original = lastDraft.original
        } else if again {
            return toast.hide()
        }
        guard !original.chinese.isEmpty else { return hint(UIStrings.Writing.noChinese, at: anchor) }
        await translate(original, at: anchor, point: point) { translations in
            let written = original.replacingChinese(with: translations)
            // WHY: Two engines may agree. There is nothing to paste then.
            guard !written.isSame(as: draft) else { return .written }
            let watch = InputWatch(), result = await DraftWriter.rewrite(draft, as: written, in: field)
            guard result == .written || result == .sent else { watch.stop(); return result }
            lastDraft = (original, written, field, nil)
            last = nil
            guard !field.facts.isTerminal else { watch.stop(); return result }
            settling = Task {
                await watch.settle(field, read: { $0.draft.flatMap { WritingText.words($0.text) == WritingText.words(written.text) ? $0 : nil } }) { if lastDraft?.written == written { lastDraft?.landed = $0 } }
            }
            return result
        }
    }

    private func explain(_ field: InputField, at anchor: CGRect) {
        let obstacle = InputField.obstacle(field.facts)
        Diagnostics.log.notice("replace: \(String(describing: obstacle), privacy: .public), terminal \(field.facts.isTerminal, privacy: .public)")
        switch obstacle {
        case .unreadable: hint(UIStrings.Writing.unreadable, at: anchor)
        case .noChinese: hint(UIStrings.Writing.noChinese, at: anchor)
        case .needsSelection: hint(UIStrings.Writing.needsSelection, at: anchor)
        }
    }

    private func hint(_ message: String, at anchor: CGRect) { toast.show(.hint(message), at: anchor) }

    private func restore(_ last: Replacement, in field: InputField, wholeField: Bool, at anchor: CGRect) async {
        finishRestoring(await FieldWriter.replace(last.original, in: field, wholeField: wholeField), original: last.original, at: anchor)
    }

    private func finishRestoring(_ result: WriteResult, original: String, at anchor: CGRect) {
        Diagnostics.log.notice("restore: \(String(describing: result), privacy: .public) at \(FieldWriter.takeRefusal() ?? "-", privacy: .public)")
        switch result {
        case .written, .sent:
            last = nil
            lastDraft = nil
            toast.show(.restored, at: anchor)
        case .refused, .failed:
            guard !Task.isCancelled || result == .failed else { return toast.hide() }
            toast.show(.kept(UIStrings.Writing.notRestored, copy: .original(original)), at: anchor)
        }
    }

    private struct Answer {
        var translations: [String] = []
        var isNarrowed = false
        var isAccepted = false
        var keepsLines = false
        var isGood: Bool { isAccepted && keepsLines }
    }

    private func answer(_ draft: WritingDraft, with engine: EngineKind) async throws -> Answer {
        let originals = draft.chinese
        var answer = Answer(isAccepted: true)
        if draft.hasMarkers, engine.isAI, let parts = draft.chinese(in: try await translation(of: draft.marked, with: engine)),
           zip(parts, originals).allSatisfy({ WritingText.isComplete($0, of: $1) }) { answer.translations = parts }
        if answer.translations.isEmpty {
            for original in originals {
                guard engine.isAI, !draft.hasMarkers, let (before, block, after) = WritingText.chineseBlock(of: original) else {
                    answer.translations.append(try await translation(of: original, with: engine))
                    continue
                }
                let text = try await translation(of: block, with: engine, within: original).trimmingCharacters(in: .whitespacesAndNewlines)
                answer.isNarrowed = true
                answer.isAccepted = answer.isAccepted && WritingText.accepts(text, forBlock: block, before: before, after: after)
                answer.translations.append(before + text + after)
            }
        }
        // WHY: An engine that hands the Chinese back has translated nothing.
        answer.isAccepted = answer.isAccepted && !originals.isEmpty && answer.translations.count == originals.count && zip(answer.translations, originals).allSatisfy {
            WritingText.isComplete($0, of: $1) && (WritingText.plain($0) != WritingText.plain($1) || !WritingText.hasProse($1))
        }
        // WHY: Fewer lines often mean a dropped sentence, but an engine may also join two. Worth another try, not a refusal.
        func lines(_ text: String) -> Int { text.split(whereSeparator: \.isNewline).count { !WritingText.plain(String($0)).isEmpty } }
        answer.keepsLines = zip(answer.translations, originals).allSatisfy { lines($0) >= lines($1) }
        return answer
    }

    private func translate(_ draft: WritingDraft, at anchor: CGRect, point: CGPoint, write: ([String]) async -> WriteResult) async {
        let chosen = controller.writingEngine, started = ContinuousClock.now
        toast.show(.working, at: anchor)
        let whole = draft.chinese.joined(separator: "\n")
        guard draft.chinese.contains(where: WritingText.hasProse) else { return hint(UIStrings.Writing.noChinese, at: anchor) }
        var engine = chosen, used = chosen, best: Answer?, problem: PopoverProblem?
        // WHY: A model may answer differently the second time. After that only Apple's engine helps out, because it keeps the text on this Mac.
        for attempt in 0..<3 where best?.isGood != true {
            if attempt == 1, !chosen.isAI || .now - started > .seconds(15) { continue }
            if attempt == 2 {
                guard chosen != .apple, controller.model.readyEngines.contains(.apple) else { break }
                engine = .apple
            }
            do {
                let next = try await answer(draft, with: engine)
                try Task.checkCancellation()
                if best == nil || next.isGood || next.isAccepted && best?.isAccepted != true { (best, used) = (next, engine) }
            } catch {
                guard !Task.isCancelled else { return toast.hide() }
                Diagnostics.log.error("inline translation failed: \(String(describing: type(of: error)), privacy: .public)")
                guard problem == nil, best == nil else { continue }
                let found = PopoverProblem(error)
                guard found.remedy == .retry else {
                    // WHY: The lookup window already knows how to download a language pack or sign in.
                    toast.hide()
                    return controller.translate(SourceText(text: whole, origin: .selection), at: point, engine: engine)
                }
                problem = found
            }
        }
        guard let best else { return problem.map { toast.show(.failed($0.message), at: anchor) } ?? toast.hide() }
        let translations = best.translations, english = translations.joined(separator: "\n")
        guard best.isAccepted else {
            // WHY: A refused answer between untouched lines reads like a finished message.
            return toast.show(.kept(UIStrings.Writing.changedCode, copy: best.isNarrowed ? .original(whole) : .translation(english)), at: anchor)
        }
        engine = used
        let translated = ContinuousClock.now
        _ = FieldWriter.takeRefusal()
        let result = await write(translations)
        let step = FieldWriter.takeRefusal() ?? "-"
        Diagnostics.log.notice("replace: \(String(describing: result), privacy: .public) at \(step, privacy: .public), \(english.count, privacy: .public) characters, \(engine.rawValue, privacy: .public) \((translated - started) / .milliseconds(1), privacy: .public) ms, pasting \((ContinuousClock.now - translated) / .milliseconds(1), privacy: .public) ms")
        guard !Task.isCancelled || result != .refused else { return toast.hide() }
        switch result {
        case .written, .sent:
            let choices = controller.model.readyEngines
            toast.show(.replaced(engine, choices: choices.contains(engine) ? choices : [engine] + choices), at: anchor,
                       choose: { [weak self] in self?.retranslate(with: $0, at: point) }, openEngines: openEngines)
        case .refused: toast.show(.kept(UIStrings.Writing.fieldChanged, copy: .translation(english)), at: anchor)
        case .failed: toast.show(.kept(UIStrings.Writing.notTaken, copy: .original(whole)), at: anchor)
        }
    }

    private func translation(of original: String, with engine: EngineKind, within message: String? = nil) async throws -> String {
        var translation = ""
        let request = TranslationRequest(text: original, source: TargetLanguageRule.chinese, target: TargetLanguageRule.english)
        for try await event in controller.makeTranslator(engine, writing: true).translate(request) {
            switch event {
            case .piece(let piece): translation += piece
            case .fellBack: translation = ""
            case .started, .wordAlignment, .translated: break
            }
        }
        // WHY: Chat boxes turn added backticks into formatting, which changes what the user wrote.
        return (message ?? original).contains("`") ? translation : translation.replacing("`", with: "")
    }
}
