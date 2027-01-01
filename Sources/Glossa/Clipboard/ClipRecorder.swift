import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore

// WHY: Keeps what is copied. It knows no window, so its promises can be tested without one: nothing copied is lost, and nothing is kept while the history is off.
@MainActor
final class ClipRecorder {
    let status: ClipStatus
    let history: ClipStore
    private let watcher: ClipboardWatcher
    private let reader: any ImageTextReading
    private let add: @Sendable (ClipCapture) async throws -> Clip?
    private var preferences = ClipboardPreferences()
    private var isPaused = false
    private var opening: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    // WHY: One clip after the other, so the limit for file copies holds. Nil when nothing is under way.
    private var following: Task<Void, Never>?
    private var followed = 0
    private var upkeep: [Task<Void, Never>] = []
    // WHY: A problem from opening the store lasts for the whole session. The next good copy must not wipe it before anyone saw it.
    private var lasting: String?
    // WHY: False while the store only works in memory. Clearing that would leave the real history on the disk.
    private var reachesFile = true
    private var isFirst = true

    init(status: ClipStatus, history: ClipStore, watcher: ClipboardWatcher, reader: any ImageTextReading,
         add: (@Sendable (ClipCapture) async throws -> Clip?)? = nil) {
        self.status = status
        self.history = history
        self.watcher = watcher
        self.reader = reader
        self.add = add ?? { try await history.add($0) }
        watcher.onAccessChange = { [weak self] _ in self?.refresh() }
        watcher.onSkip = { [weak self] in self?.status.skipsNext = false }
        watcher.onRefusal = { [weak self] refusal in
            self?.status.problem = switch refusal {
            case .tooLarge: UIStrings.text("The last copy was too large to keep.", "刚才复制的内容太大，没有保存。")
            case .withoutFile: UIStrings.text("The app did not hand over a file. Save it first, then copy it in Finder.", "那个 App 没有给出文件，没能保存。请先存到本地，再从访达复制。")
            }
        }
        // WHY: One after the other, so clips are stored in the order they were copied.
        watcher.onCapture = { [weak self] capture in
            guard let self else { return }
            writing = Task { [weak self, opening, previous = writing] in
                // WHY: Opening reports its own result. It must not overwrite what a copy made meanwhile has to say.
                await opening?.value
                await previous?.value
                await self?.record(capture)
            }
        }
    }

    func apply(_ preferences: ClipboardPreferences) {
        let old = self.preferences
        self.preferences = preferences
        if preferences.isOn {
            open()
            if isPaused { watcher.stop() } else { watcher.start(ClipRules(preferences)) }
        } else {
            isPaused = false
            watcher.stop()
        }
        // WHY: The settings promise that a shorter time deletes at once, also what an earlier session left behind while recording is off.
        if old.retention != preferences.retention, !isFirst {
            if opening != nil {
                Task { await change { try await $0.setRetention(preferences.retention) } }
            } else if history.hasFile { open() }
        }
        // WHY: A crash may have left unencrypted copies. With the history off nothing else would open the store and delete them.
        if isFirst, !preferences.isOn, history.hasCopies { open() }
        isFirst = false
        refresh()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        apply(preferences)
    }

    func skipNext() {
        watcher.skipsNext.toggle()
        refresh()
    }

    // WHY: Nothing is written to disk before the user turns the history on or opens the library.
    func open() {
        guard opening == nil else { return }
        opening = Task { [weak self, history] in
            let issue = await history.open()
            // WHY: The choice may have changed since launch, while the store was still closed.
            if let retention = self?.preferences.retention { try? await history.setRetention(retention) }
            self?.lasting = issue?.message
            self?.reachesFile = switch issue { case nil, .setAside: true; default: false }
            self?.status.problem = issue?.message
            if await history.categories().isEmpty { try? await history.setCategories(ClipCategory.starters, movingOrphansTo: nil) }
            self?.status.usage = await history.usage()
            self?.readImages()
        }
        upkeep = [
            Task { [history] in
                // WHY: Old clips must go even when nothing else happens for days.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3600), tolerance: .seconds(300)) } catch { return }
                    try? await history.purgeExpired(at: .now)
                }
            },
            Task { [weak self, history] in
                for await _ in history.changes {
                    self?.status.usage = await history.usage()
                    // WHY: Pictures also arrive with an import.
                    self?.readImages()
                }
            },
        ]
    }

    // WHY: Command-C may be a moment old when the panel opens or Glossa quits. This looks now instead of at the next tick and waits until the copy is stored.
    func settle() async {
        watcher.poll()
        guard opening != nil else { return }
        await opening?.value
        await writing?.value
    }

    // WHY: For the panel, which may not keep the user waiting. A stored copy always wins over the clock, so this only gives up on slow ones.
    func settle(within limit: Duration) async {
        var isDone = false
        Task {
            await settle()
            isDone = true
        }
        let end = ContinuousClock.now + limit
        while !isDone, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(4)) }
    }

    // WHY: Nil when there is nothing yet, because opening the store only to count would create it.
    func expiring(under retention: ClipRetention) async -> Int? {
        guard opening != nil || history.hasFile else { return nil }
        open()
        await opening?.value
        return await history.expiring(under: retention, at: .now)
    }

    // WHY: A copy still on its way would come back after the clearing, so it is stored first. False means the old history is still there.
    func clear() async -> Bool {
        guard opening != nil || history.hasFile else { return true }
        open()
        await settle()
        guard reachesFile else { return false }
        // WHY: A copy that finishes later finds its clip gone and is deleted then. Until that has happened, not everything is cleared.
        let hasSettled = await settleFiles()
        do {
            try await history.clearHistory()
            if !hasSettled { throw ClipStoreError.copiesRemain }
        } catch {
            failed(error)
            return false
        }
        status.problem = lasting
        return true
    }

    func refreshUsage() {
        guard opening != nil else { return }
        Task { status.usage = await history.usage() }
    }

    func stop() {
        watcher.stop()
        reading?.cancel()
        upkeep.forEach { $0.cancel() }
    }

    private func record(_ capture: ClipCapture) async {
        do {
            let clip = try await add(capture)
            status.problem = lasting
            if clip?.kind == .image { readImages() }
            // WHY: Copying a file can take long or wait for an answer to macOS. The next copy must not.
            if let clip, clip.kind == .file { follow(clip) }
        } catch {
            failed()
        }
    }

    private func follow(_ clip: Clip) {
        followed += 1
        following = Task { [weak self, history, previous = following, mine = followed, copies = preferences.copiesPassingFiles] in
            await previous?.value
            await history.follow(clip, copyingPassingFiles: copies)
            if self?.followed == mine { self?.following = nil }
        }
    }

    // WHY: Bounded, because macOS may be asking the user about a folder. False when a file is still being copied.
    func settleFiles(within limit: Duration = .seconds(2)) async -> Bool {
        let end = ContinuousClock.now + limit
        while following != nil, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
        return following == nil
    }

    func change(_ work: @Sendable (ClipStore) async throws -> Void) async {
        do {
            try await work(history)
            status.problem = lasting
        } catch {
            failed(error)
        }
    }

    private func failed(_ error: (any Error)? = nil) {
        status.problem = error as? ClipStoreError == .copiesRemain
            ? UIStrings.text("The history is cleared, but a copied file is still being deleted. Keyling tries again every hour.", "历史已清除，但还有文件副本没删掉，Keyling 每小时会再试一次。")
            : UIStrings.text("The last change could not be saved. The disk may be full.", "刚才的改动没有存上，可能是磁盘已满。")
        // WHY: Says only that it happened. An error text could hold what was copied.
        Diagnostics.log.error("clipboard: a change could not be stored")
    }

    // WHY: One image at a time at low priority, on this Mac only.
    private func readImages() {
        guard reading == nil else { return }
        reading = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled, let self, let clip = await history.imagesAwaitingText(limit: 1).first {
                let words = await readWords(in: clip.id)
                // WHY: An empty answer is stored too. Otherwise a picture without words would be read again and again.
                do { try await history.setRecognizedText(words ?? "", for: clip) } catch { break }
            }
            self?.reading = nil
        }
    }

    private func readWords(in id: Clip.ID) async -> String? {
        guard let items = try? await history.payload(of: id),
              let data = items.lazy.flatMap(\.representations).first(where: { NSImage.imageTypes.contains($0.type) })?.data,
              let image = await PinClipboard.decode(data), let lines = try? await reader.lines(in: image) else { return nil }
        return lines.map(\.text).joined(separator: "\n")
    }

    func recognize(_ id: Clip.ID) async -> String? {
        if let known = try? await history.text(of: id), !known.isEmpty { return known }
        guard let clip = await history.clip(id), let words = await readWords(in: id) else { return nil }
        await change { try await $0.setRecognizedText(words, for: clip) }
        return words.isEmpty ? nil : words
    }

    private func refresh() {
        status.skipsNext = watcher.skipsNext
        status.recording = if !preferences.isOn { .off } else if isPaused { .paused } else if watcher.access != .allowed { .needsAccess } else { .on }
    }
}

extension ClipStoreIssue {
    var message: String {
        switch self {
        case .setAside: UIStrings.text("The old clipboard history could not be read. Keyling kept its files and started a new one.",
                                       "旧的剪贴板记录读不出来。Keyling 保留了原文件，并新建了一份。")
        case .newerVersion: UIStrings.text("A newer Keyling saved this history. Update Keyling. Until then, copies are kept only until you quit.",
                                           "这份记录由更新版本的 Keyling 保存。请更新；在此之前，新内容只保留到退出。")
        case .unavailable: UIStrings.text("The clipboard history could not be opened. Quit and reopen Keyling. Until then, copies are kept only until you quit.",
                                          "剪贴板记录打不开。请退出并重新打开 Keyling；在此之前，新内容只保留到退出。")
        }
    }
}

extension ClipCategory {
    static var starters: [ClipCategory] {
        [ClipCategory(name: UIStrings.text("Prompts", "提示词"), symbol: "text.quote", tint: .green),
         ClipCategory(name: UIStrings.text("Birthdays", "生日"), symbol: "gift", tint: .pink),
         ClipCategory(name: UIStrings.text("IDs", "证件"), symbol: "person.text.rectangle", tint: .orange, isPrivate: true),
         ClipCategory(name: UIStrings.text("Other", "其他"), symbol: "tray")]
    }
}
