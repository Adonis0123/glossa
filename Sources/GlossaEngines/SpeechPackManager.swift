import CryptoKit
import Foundation
import GlossaCore

// WHY: Keep on-demand downloads HTTPS-only, size-bounded, and SHA-256 verified before extraction.
public actor SpeechPackManager: SpeechPackManaging {
    public static let maxRedirects = 5
    private static let verifiedMarker = ".verified.sha256"

    public let rootDirectory: URL
    private let session: URLSession

    public init(rootDirectory: URL? = nil, session: URLSession = URLSession(configuration: .ephemeral)) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = support.appendingPathComponent("Glossa/models/speech", isDirectory: true)
        }
        self.session = session
    }

    public nonisolated func runtimeDirectory() -> URL {
        rootDirectory.appendingPathComponent("runtime-\(SpeechCatalog.sherpaRuntimeVersion)", isDirectory: true)
    }

    public nonisolated func packDirectory(for packID: String) -> URL {
        rootDirectory.appendingPathComponent(packID, isDirectory: true)
    }

    public nonisolated func runtimeLibraryURL() -> URL? {
        let dir = runtimeDirectory()
        let direct = dir.appendingPathComponent("lib/libsherpa-onnx-c-api.dylib")
        if FileManager.default.isReadableFile(atPath: direct.path) { return direct }
        if let found = findFile(named: "libsherpa-onnx-c-api.dylib", under: dir) { return found }
        return nil
    }

    public nonisolated func isPackInstalled(_ packID: String) -> Bool {
        guard let pack = SpeechCatalog.pack(id: packID) else { return false }
        let dir = packDirectory(for: packID)
        let marker = dir.appendingPathComponent(Self.verifiedMarker)
        guard let saved = try? String(contentsOf: marker, encoding: .utf8),
              saved.trimmingCharacters(in: .whitespacesAndNewlines) == expectedManifestFingerprint(for: pack) else { return false }
        return findModelEntrypoint(for: pack, under: dir) != nil
    }

    public nonisolated func installedPackIDs() -> [String] {
        guard runtimeLibraryURL() != nil else { return [] }
        return SpeechCatalog.offlinePacks.map(\.id).filter { isPackInstalled($0) }
    }

    public nonisolated func statuses() -> [SpeechPackStatus] {
        SpeechCatalog.offlinePacks.map { pack in
            let dir = packDirectory(for: pack.id)
            let installed = isPackInstalled(pack.id) && runtimeLibraryURL() != nil
            let bytes = installed ? directoryBytes(dir) : 0
            return SpeechPackStatus(pack: pack, isInstalled: installed, installedBytes: bytes, directory: dir)
        }
    }

    public func installPack(
        _ packID: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> SpeechPackStatus {
        guard let pack = SpeechCatalog.pack(id: packID) else { throw SpeechPackError.unknownPack(packID) }
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        let needRuntime = runtimeLibraryURL() == nil
        let runtimeAsset = SpeechCatalog.currentMacOSRuntime
        let totalSteps = Double(pack.assets.count + (needRuntime ? 1 : 0))
        var completed = 0.0

        if needRuntime {
            let rtDir = runtimeDirectory()
            let base = completed
            try await downloadAndInstallAsset(runtimeAsset, into: rtDir) { frac in
                progress?((base + frac) / totalSteps)
            }
            completed += 1.0
        }

        let targetDir = packDirectory(for: pack.id)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        for asset in pack.assets {
            try Task.checkCancellation()
            let base = completed
            try await downloadAndInstallAsset(asset, into: targetDir) { frac in
                progress?((base + frac) / totalSteps)
            }
            completed += 1.0
        }

        let marker = targetDir.appendingPathComponent(Self.verifiedMarker)
        try expectedManifestFingerprint(for: pack).write(to: marker, atomically: true, encoding: .utf8)
        progress?(1.0)
        return SpeechPackStatus(
            pack: pack,
            isInstalled: isPackInstalled(pack.id) && runtimeLibraryURL() != nil,
            installedBytes: directoryBytes(targetDir),
            directory: targetDir
        )
    }

    public func removePack(_ packID: String) throws {
        let dir = packDirectory(for: packID)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.removeItem(at: dir)
    }

    private func downloadAndInstallAsset(
        _ asset: SpeechAssetDescriptor,
        into destination: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let tempFile = destination.appendingPathComponent(".\(asset.fileName).download")
        if FileManager.default.fileExists(atPath: tempFile.path) {
            try? FileManager.default.removeItem(at: tempFile)
        }
        defer { try? FileManager.default.removeItem(at: tempFile) }

        guard var currentURL = URL(string: asset.url), currentURL.scheme?.lowercased() == "https" else {
            throw SpeechPackError.invalidURL(asset.url)
        }

        var responseBytes: URLSession.AsyncBytes?
        var expectedLength = asset.expectedBytes
        for hop in 0...Self.maxRedirects {
            try Task.checkCancellation()
            var req = URLRequest(url: currentURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 300
            let (bytes, response) = try await session.bytes(for: req, delegate: NoRedirect.shared)
            guard let http = response as? HTTPURLResponse else { throw SpeechPackError.httpStatus(0) }
            if (300..<400).contains(http.statusCode), let loc = http.value(forHTTPHeaderField: "Location"),
               let next = URL(string: loc, relativeTo: currentURL)?.absoluteURL {
                guard hop < Self.maxRedirects else { throw SpeechPackError.redirectLimitExceeded }
                guard next.scheme?.lowercased() == "https" else {
                    throw SpeechPackError.insecureRedirect(next.absoluteString)
                }
                currentURL = next
                continue
            }
            guard (200..<300).contains(http.statusCode) else { throw SpeechPackError.httpStatus(http.statusCode) }
            if http.expectedContentLength > 0 { expectedLength = http.expectedContentLength }
            responseBytes = bytes
            break
        }
        guard let bytes = responseBytes else { throw SpeechPackError.redirectLimitExceeded }

        FileManager.default.createFile(atPath: tempFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempFile)
        defer { try? handle.close() }

        var hasher = SHA256()
        var received: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(65_536)

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if received > asset.expectedBytes {
                    throw SpeechPackError.sizeMismatch(expected: asset.expectedBytes, actual: received)
                }
                progress?(min(0.95, Double(received) / Double(max(expectedLength, 1))))
            }
        }
        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        try handle.close()

        guard received == asset.expectedBytes else {
            throw SpeechPackError.sizeMismatch(expected: asset.expectedBytes, actual: received)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == asset.expectedSha256.lowercased() else {
            throw SpeechPackError.checksumMismatch(expected: asset.expectedSha256, actual: digest)
        }

        if asset.extract {
            try extractTarBz2(archive: tempFile, into: destination)
        } else {
            let finalURL = destination.appendingPathComponent(asset.fileName)
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: tempFile, to: finalURL)
        }
        progress?(1.0)
    }

    private func extractTarBz2(archive: URL, into destination: URL) throws {
        // WHY: Verify tar entries contain no path traversal before extracting into Application Support.
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        list.arguments = ["-tjf", archive.path]
        let listPipe = Pipe()
        list.standardOutput = listPipe
        try list.run()
        let listingData = (try listPipe.fileHandleForReading.readToEnd()) ?? Data()
        let listing = String(decoding: listingData, as: UTF8.self)
        list.waitUntilExit()
        guard list.terminationStatus == 0 else { throw SpeechPackError.extractionFailed("Unable to inspect archive.") }
        for line in listing.split(separator: "\n") {
            let entry = String(line)
            if entry.hasPrefix("/") || entry.split(separator: "/").contains("..") {
                throw SpeechPackError.extractionFailed("Archive contains unsafe path: \(entry)")
            }
        }

        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xjf", archive.path, "-C", destination.path]
        let errPipe = Pipe()
        extract.standardError = errPipe
        try extract.run()
        let errData = (try errPipe.fileHandleForReading.readToEnd()) ?? Data()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else {
            throw SpeechPackError.extractionFailed(String(decoding: errData, as: UTF8.self))
        }
    }

    private nonisolated func expectedManifestFingerprint(for pack: SpeechPackDescriptor) -> String {
        pack.assets.map { "\($0.fileName):\($0.expectedBytes):\($0.expectedSha256)" }.joined(separator: "\n")
    }

    private nonisolated func findModelEntrypoint(for pack: SpeechPackDescriptor, under dir: URL) -> URL? {
        switch pack.kind {
        case .matcha:
            return findFile(named: "model-steps-3.onnx", under: dir)
        case .kokoro:
            return findFile(named: "model.onnx", under: dir) ?? findFile(named: "model.int8.onnx", under: dir)
        case .vits:
            return findFirstFile(withSuffix: ".onnx", under: dir)
        }
    }

    public nonisolated func findFile(named target: String, under root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == target {
            return url
        }
        return nil
    }

    public nonisolated func findFirstFile(withSuffix suffix: String, under root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent.hasSuffix(suffix) {
            return url
        }
        return nil
    }

    private nonisolated func directoryBytes(_ root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
