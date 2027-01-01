import Foundation

public enum BrowserNativeMessaging {
    public static let hostName = "io.github.adonis0123.glossa"
    public static let defaultExtensionID = "kfcbnlmcbmgbpbofklaepeclfklhejfe"
    public static let helperExecutableName = "GlossaBrowserHost"
    public static let maxNativeMessageBytes = 24 * 1024 * 1024
    public static let maxIPCMessageBytes = 128 * 1024
    public static let maxTextBytes = 64 * 1024
    public static let maxDecodedImageBytes = 16 * 1024 * 1024
    public static let maxSocketPathBytes = 100

    public struct BrowserTarget: Equatable, Sendable {
        public let appSupportRelativePath: String
        public let applicationNames: [String]

        public init(appSupportRelativePath: String, applicationNames: [String]) {
            self.appSupportRelativePath = appSupportRelativePath
            self.applicationNames = applicationNames
        }
    }

    public static let macOSBrowserTargets: [BrowserTarget] = [
        BrowserTarget(appSupportRelativePath: "Google/Chrome", applicationNames: ["Google Chrome.app"]),
        BrowserTarget(appSupportRelativePath: "Microsoft Edge", applicationNames: ["Microsoft Edge.app"]),
        BrowserTarget(appSupportRelativePath: "Chromium", applicationNames: ["Chromium.app"]),
        BrowserTarget(appSupportRelativePath: "BraveSoftware/Brave-Browser", applicationNames: ["Brave Browser.app"]),
        BrowserTarget(appSupportRelativePath: "Vivaldi", applicationNames: ["Vivaldi.app"]),
        BrowserTarget(appSupportRelativePath: "Arc/User Data", applicationNames: ["Arc.app"]),
        BrowserTarget(appSupportRelativePath: "Google/Chrome Beta", applicationNames: ["Google Chrome Beta.app"]),
        BrowserTarget(appSupportRelativePath: "Google/Chrome Canary", applicationNames: ["Google Chrome Canary.app"]),
    ]

    public static func defaultAppSupportDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home.appendingPathComponent("Library/Application Support/Glossa", isDirectory: true)
    }

    public static func tempImageDirectory(
        appSupport: URL = defaultAppSupportDirectory()
    ) -> URL {
        appSupport.appendingPathComponent("browser-tmp", isDirectory: true)
    }

    public static func socketURL(
        appSupport: URL = defaultAppSupportDirectory(),
        fallbackTempDirectory: URL? = nil
    ) -> URL {
        let primary = appSupport.appendingPathComponent("ipc.sock")
        if primary.path.utf8.count <= maxSocketPathBytes {
            return primary
        }
        if let fallbackTempDirectory {
            return fallbackTempDirectory.appendingPathComponent("glossa-ipc.sock")
        }
        return primary
    }

    public static func isValidExtensionID(_ id: String) -> Bool {
        guard id.count == 32 else { return false }
        return id.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
    }

    public static func buildManifestJSON(
        executablePath: String,
        extraExtensionIDs: [String] = []
    ) -> Data {
        var origins = ["chrome-extension://\(defaultExtensionID)/"]
        var seen: Set<String> = [defaultExtensionID]
        for raw in extraExtensionIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if isValidExtensionID(id), seen.insert(id).inserted {
                origins.append("chrome-extension://\(id)/")
            }
        }
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "Keyling Desktop Translator Native Messaging Host",
            "path": executablePath,
            "type": "stdio",
            "allowed_origins": origins,
        ]
        return (try? JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
    }

    public static func browserManifestDestinations(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil
    ) -> [URL] {
        let fm = FileManager.default
        let appSupportRoot = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let appDirs = applicationsDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        var destinations: [URL] = []
        for target in macOSBrowserTargets {
            let parent = appSupportRoot.appendingPathComponent(target.appSupportRelativePath, isDirectory: true)
            let parentExists = isRealDirectory(parent, fileManager: fm)
            let appInstalled = target.applicationNames.contains { name in
                appDirs.contains { fm.fileExists(atPath: $0.appendingPathComponent(name).path) }
            }
            guard parentExists || appInstalled else { continue }
            let hostsDir = parent.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            destinations.append(hostsDir.appendingPathComponent("\(hostName).json"))
        }
        return destinations
    }

    public static func resolveImageExtension(mimeType: String?) -> String {
        switch mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "image/jpeg", "image/jpg": return ".jpg"
        case "image/webp": return ".webp"
        case "image/gif": return ".gif"
        case "image/bmp": return ".bmp"
        case "image/tiff": return ".tiff"
        case "image/heic": return ".heic"
        case "image/avif": return ".avif"
        default: return ".png"
        }
    }

    public static func isSafeTempImagePath(
        _ path: String,
        tempRoot: URL = tempImageDirectory()
    ) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let candidate = URL(fileURLWithPath: trimmed)
        guard candidate.lastPathComponent.hasPrefix("chrome-") else { return false }
        if let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return false
        }
        let resolvedRoot = canonicalPath(tempRoot)
        let resolvedParent = canonicalPath(candidate.deletingLastPathComponent())
        let resolvedCandidate = canonicalPath(candidate)
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedParent == resolvedRoot && resolvedCandidate.hasPrefix(prefix) && resolvedCandidate.count > prefix.count
    }

    public static func tryDeleteTempImageIfSafe(
        _ url: URL,
        tempRoot: URL = tempImageDirectory()
    ) {
        guard isSafeTempImagePath(url.path, tempRoot: tempRoot) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public static func cleanupStaleTempImages(
        tempRoot: URL = tempImageDirectory(),
        maxAge: TimeInterval = 3600,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        guard isRealDirectory(tempRoot, fileManager: fm),
              let items = try? fm.contentsOfDirectory(
                at: tempRoot,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              )
        else { return }
        let cutoff = now.addingTimeInterval(-maxAge)
        for item in items {
            guard isSafeTempImagePath(item.path, tempRoot: tempRoot),
                  let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  modified < cutoff
            else { continue }
            try? fm.removeItem(at: item)
        }
    }

    public static func decodeBase64Image(_ raw: String) -> Data? {
        let stripped = raw.filter { !$0.isWhitespace && !$0.isNewline }
        guard !stripped.isEmpty else { return nil }
        return Data(base64Encoded: stripped)
    }

    public static func handleNativeRequest(
        _ data: Data,
        version: String,
        tempRoot: URL = tempImageDirectory(),
        isAppRunning: () -> Bool,
        dispatch: (BrowserIPCCommand) -> BrowserIPCResponse
    ) -> BrowserIPCResponse {
        guard let rawString = String(data: data, encoding: .utf8),
              !rawString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("Empty request.")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure("Malformed JSON request.")
        }
        guard let action = (object["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !action.isEmpty else {
            return .failure("Missing action.")
        }

        switch action {
        case "ping":
            let live = dispatch(.ping)
            if live.ok {
                return BrowserIPCResponse(
                    ok: true,
                    running: live.running ?? isAppRunning(),
                    version: live.version ?? version,
                    error: nil
                )
            }
            return .failure(live.error ?? "Could not reach Keyling.")

        case "translateText":
            guard let rawText = object["text"] as? String else {
                return .failure("Missing text.")
            }
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return .failure("Empty text.")
            }
            guard text.utf8.count <= maxTextBytes else {
                return .failure("Selected text is too long.")
            }
            let response = dispatch(.translateText(text: text))
            return response.ok ? .ok : .failure(response.error ?? "Could not reach Keyling.")

        case "translateImage":
            guard let rawBase64 = object["imageBase64"] as? String else {
                return .failure("Missing image data.")
            }
            let trimmedBase64 = rawBase64.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBase64.isEmpty else {
                return .failure("Empty image data.")
            }
            guard let imageBytes = decodeBase64Image(trimmedBase64) else {
                return .failure("Invalid base64 image data.")
            }
            guard !imageBytes.isEmpty, imageBytes.count <= maxDecodedImageBytes else {
                return .failure("Image exceeds the 16 MB browser transfer limit.")
            }
            let mimeType = object["mimeType"] as? String
            let ext = resolveImageExtension(mimeType: mimeType)
            guard let tempURL = writeTempImage(imageBytes, extension: ext, tempRoot: tempRoot) else {
                return .failure("Could not stage browser image.")
            }
            let response = dispatch(.translateImage(imagePath: tempURL.path, deleteAfterLoad: true))
            if !response.ok {
                tryDeleteTempImageIfSafe(tempURL, tempRoot: tempRoot)
                return .failure(response.error ?? "Could not reach Keyling.")
            }
            return .ok

        default:
            return .failure("Unsupported action '\(action)'.")
        }
    }

    private static func writeTempImage(_ bytes: Data, extension ext: String, tempRoot: URL) -> URL? {
        let fm = FileManager.default
        if let values = try? tempRoot.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            return nil
        }
        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempRoot.path)
        } catch {
            return nil
        }
        guard isRealDirectory(tempRoot, fileManager: fm) else { return nil }
        let fileName = "chrome-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())\(ext)"
        let target = tempRoot.appendingPathComponent(fileName)
        guard !fm.fileExists(atPath: target.path),
              fm.createFile(atPath: target.path, contents: bytes, attributes: [.posixPermissions: 0o600]),
              isSafeTempImagePath(target.path, tempRoot: tempRoot)
        else {
            try? fm.removeItem(at: target)
            return nil
        }
        return target
    }

    private static func isRealDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            return false
        }
        return true
    }

    private static func canonicalPath(_ url: URL) -> String {
        var current = url.standardizedFileURL
        var trailing: [String] = []
        while !FileManager.default.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            trailing.append(current.lastPathComponent)
            current = parent
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }
}

public enum BrowserIPCCommand: Codable, Equatable, Sendable {
    case ping
    case translateText(text: String)
    case translateImage(imagePath: String, deleteAfterLoad: Bool)
}

public struct BrowserIPCResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var running: Bool?
    public var version: String?
    public var error: String?

    public init(ok: Bool, running: Bool? = nil, version: String? = nil, error: String? = nil) {
        self.ok = ok
        self.running = running
        self.version = version
        self.error = error
    }

    public static let ok = BrowserIPCResponse(ok: true)

    public static func pong(running: Bool, version: String) -> BrowserIPCResponse {
        BrowserIPCResponse(ok: true, running: running, version: version)
    }

    public static func failure(_ message: String) -> BrowserIPCResponse {
        BrowserIPCResponse(ok: false, error: message)
    }
}

public enum NativeMessageFraming {
    public enum FramingError: Error, Equatable, Sendable {
        case messageTooLarge
        case truncated
    }

    public static func encode(_ payload: Data) -> Data {
        var length = UInt32(payload.count).littleEndian
        var framed = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
        framed.append(payload)
        return framed
    }

    public static func decodeLength(_ header: Data) -> UInt32? {
        guard header.count == 4 else { return nil }
        return header.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self))
        }
    }

    public static func readMessage(
        maxBytes: Int = BrowserNativeMessaging.maxNativeMessageBytes,
        readChunk: (Int) throws -> Data
    ) throws -> Data? {
        guard let header = try readExact(count: 4, allowCleanEOF: true, readChunk: readChunk) else {
            return nil
        }
        guard let length = decodeLength(header) else {
            throw FramingError.truncated
        }
        if length == 0 {
            return Data()
        }
        guard length <= UInt32(maxBytes) else {
            throw FramingError.messageTooLarge
        }
        guard let body = try readExact(count: Int(length), allowCleanEOF: false, readChunk: readChunk) else {
            throw FramingError.truncated
        }
        return body
    }

    private static func readExact(
        count: Int,
        allowCleanEOF: Bool,
        readChunk: (Int) throws -> Data
    ) throws -> Data? {
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            let chunk = try readChunk(count - result.count)
            if chunk.isEmpty {
                if allowCleanEOF && result.isEmpty {
                    return nil
                }
                throw FramingError.truncated
            }
            result.append(chunk)
        }
        return result
    }
}
