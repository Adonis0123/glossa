import AppKit
import Darwin
import Foundation
import GlossaCore

final class BrowserIPCServer: @unchecked Sendable {
    private let socketURL: URL
    private let handler: @Sendable (BrowserIPCCommand) -> BrowserIPCResponse
    private let acceptQueue = DispatchQueue(label: "io.github.adonis0123.glossa.browser-ipc.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "io.github.adonis0123.glossa.browser-ipc.worker", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var source: DispatchSourceRead?
    private var listeningFD: Int32 = -1
    private var ownsSocketFile = false

    init(socketURL: URL, handler: @escaping @Sendable (BrowserIPCCommand) -> BrowserIPCResponse) {
        self.socketURL = socketURL
        self.handler = handler
    }

    @discardableResult
    func start() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard source == nil else { return true }

        let parent = socketURL.deletingLastPathComponent()
        let fm = FileManager.default
        if let values = try? parent.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            return false
        }
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        } catch {
            return false
        }

        let path = socketURL.path
        removeStaleSocketIfPresent(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            Darwin.close(fd)
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return false
        }
        guard Darwin.chmod(path, 0o600) == 0 else {
            Darwin.close(fd)
            removeStaleSocketIfPresent(path)
            return false
        }
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            removeStaleSocketIfPresent(path)
            return false
        }

        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        readSource.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listeningFD: fd)
        }
        let socketPathCopy = path
        readSource.setCancelHandler {
            Darwin.close(fd)
            BrowserIPCServer.unlinkIfSocket(socketPathCopy)
        }
        listeningFD = fd
        ownsSocketFile = true
        source = readSource
        readSource.resume()
        return true
    }

    func stop() {
        stateLock.lock()
        let activeSource = source
        let shouldUnlink = ownsSocketFile
        source = nil
        listeningFD = -1
        ownsSocketFile = false
        stateLock.unlock()

        if let activeSource {
            activeSource.cancel()
        } else if shouldUnlink {
            Self.unlinkIfSocket(socketURL.path)
        }
    }

    deinit {
        stop()
    }

    private func acceptPendingConnections(listeningFD: Int32) {
        while true {
            let clientFD = Darwin.accept(listeningFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            let handler = self.handler
            workerQueue.async {
                Self.handleClient(fd: clientFD, handler: handler)
            }
        }
    }

    private static func handleClient(
        fd: Int32,
        handler: @Sendable (BrowserIPCCommand) -> BrowserIPCResponse
    ) {
        defer { Darwin.close(fd) }
        // WHY: Accepted sockets inherit O_NONBLOCK from the listener; restore blocking I/O so SO_RCVTIMEO applies.
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            return
        }

        let response: BrowserIPCResponse
        do {
            guard let requestData = try NativeMessageFraming.readMessage(
                maxBytes: BrowserNativeMessaging.maxIPCMessageBytes,
                readChunk: { try readFD(fd, maxBytes: $0) }
            ) else {
                return
            }
            let command = try JSONDecoder().decode(BrowserIPCCommand.self, from: requestData)
            response = handler(command)
        } catch {
            response = .failure("Malformed IPC request.")
        }

        if let payload = try? JSONEncoder().encode(response) {
            _ = writeAll(fd, data: NativeMessageFraming.encode(payload))
        }
    }

    private func removeStaleSocketIfPresent(_ path: String) {
        Self.unlinkIfSocket(path)
    }

    private static func unlinkIfSocket(_ path: String) {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return }
        _ = Darwin.unlink(path)
    }

    private static func readFD(_ fd: Int32, maxBytes: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, maxBytes)
            }
            if count > 0 { return Data(buffer.prefix(count)) }
            if count == 0 { return Data() }
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func writeAll(_ fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let written = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if written > 0 {
                    sent += written
                    continue
                }
                if written < 0, errno == EINTR {
                    continue
                }
                return false
            }
            return true
        }
    }
}

@MainActor
final class BrowserExtensionHost {
    var onTranslateText: ((String) -> BrowserIPCResponse)?
    var onTranslateImage: ((URL, Bool) -> BrowserIPCResponse)?

    private var server: BrowserIPCServer?

    static func helperExecutableURL(in bundle: Bundle = .main) -> URL {
        bundle.bundleURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(BrowserNativeMessaging.helperExecutableName)
    }

    nonisolated static func isTransientBundlePath(_ bundleURL: URL) -> Bool {
        let path = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if path.contains(".noindex/") || path.contains("/DerivedData/") {
            return true
        }
        let tempRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let tempPrefix = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        return path.hasPrefix(tempPrefix)
    }

    static func isEligibleProductionBundle(
        bundle: Bundle = .main,
        needsInstallation: Bool = LaunchContext.needsInstallation
    ) -> Bool {
        #if DEBUG
        if PreviewSnapshots.isPreviewProcess { return false }
        #endif
        guard !needsInstallation,
              !isTransientBundlePath(bundle.bundleURL),
              bundle.bundleIdentifier == BrowserNativeMessaging.hostName else {
            return false
        }
        let helper = helperExecutableURL(in: bundle)
        return FileManager.default.isExecutableFile(atPath: helper.path)
    }

    nonisolated static func makeCommandHandler(
        appVersion: String,
        tempRoot: URL = BrowserNativeMessaging.tempImageDirectory(),
        onTranslateText: @escaping @Sendable (String) -> BrowserIPCResponse,
        onTranslateImage: @escaping @Sendable (URL, Bool) -> BrowserIPCResponse
    ) -> @Sendable (BrowserIPCCommand) -> BrowserIPCResponse {
        { command in
            switch command {
            case .ping:
                return .pong(running: true, version: appVersion)
            case .translateText(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.utf8.count <= BrowserNativeMessaging.maxTextBytes else {
                    return .failure("Invalid text request.")
                }
                return onTranslateText(trimmed)
            case .translateImage(let path, let deleteAfterLoad):
                guard BrowserNativeMessaging.isSafeTempImagePath(path, tempRoot: tempRoot) else {
                    return .failure("Unsafe image path.")
                }
                return onTranslateImage(URL(fileURLWithPath: path), deleteAfterLoad)
            }
        }
    }

    private nonisolated static func runOnMain(
        _ work: @escaping @MainActor () -> BrowserIPCResponse
    ) -> BrowserIPCResponse {
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: BrowserIPCResponse = .failure("Keyling was busy.") }
        let box = Box()
        Task { @MainActor in
            box.value = work()
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 2) == .success else {
            return .failure("Keyling did not respond in time.")
        }
        return box.value
    }

    func start() {
        guard Self.isEligibleProductionBundle() else { return }
        let helperPath = Self.helperExecutableURL().standardizedFileURL.path
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"

        Task.detached(priority: .utility) {
            BrowserNativeMessaging.cleanupStaleTempImages()
            Self.registerManifests(helperPath: helperPath)
        }

        let socketURL = BrowserNativeMessaging.socketURL(fallbackTempDirectory: Self.darwinUserTempDirectory())
        let handler = Self.makeCommandHandler(
            appVersion: appVersion,
            onTranslateText: { [weak self] text in
                Self.runOnMain {
                    guard let self else { return .failure("Keyling is closing.") }
                    return self.onTranslateText?(text) ?? .failure("Keyling is not ready.")
                }
            },
            onTranslateImage: { [weak self] url, deleteAfterLoad in
                Self.runOnMain {
                    guard let self else { return .failure("Keyling is closing.") }
                    return self.onTranslateImage?(url, deleteAfterLoad) ?? .failure("Keyling is not ready.")
                }
            }
        )
        let server = BrowserIPCServer(socketURL: socketURL, handler: handler)
        if server.start() {
            self.server = server
        }
    }

    func stop() {
        server?.stop()
        server = nil
    }

    @discardableResult
    nonisolated static func registerManifests(
        helperPath: String,
        destinations: [URL]? = nil
    ) -> Int {
        let fm = FileManager.default
        let data = BrowserNativeMessaging.buildManifestJSON(executablePath: helperPath)
        let targets = destinations ?? BrowserNativeMessaging.browserManifestDestinations()
        var written = 0
        for manifestURL in targets {
            let dir = manifestURL.deletingLastPathComponent()
            if let dirValues = try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]),
               dirValues.isSymbolicLink == true {
                continue
            }
            if let fileValues = try? manifestURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
               fileValues.isSymbolicLink == true {
                continue
            }
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if let existing = try? Data(contentsOf: manifestURL), existing == data {
                    written += 1
                    continue
                }
                try data.write(to: manifestURL, options: .atomic)
                written += 1
            } catch {
                continue
            }
        }
        return written
    }

    nonisolated static func darwinUserTempDirectory() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0, length < buffer.count else { return nil }
        let path = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
