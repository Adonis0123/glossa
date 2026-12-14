import Foundation
import Security
import GlossaCore

/// Uses the system OpenSSL executable for SHA-256, and Security for JWT verification.
/// No shell interpolation, credential files, or additional package dependencies.
enum OAuthCrypto {
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ value: String) throws -> Data {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)) else { throw EngineError.unauthorized }
        return data
    }
    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw EngineError.unauthorized }
        return base64URL(Data(bytes))
    }
    static func challenge(_ verifier: String) throws -> String {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["dgst", "-sha256", "-binary"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(verifier.utf8))
        try input.fileHandleForWriting.close()
        let digest = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, digest.count == 32 else { throw EngineError.unauthorized }
        return base64URL(digest)
    }
    private static func der(_ tag: UInt8, _ bytes: Data) -> Data {
        var length = bytes.count
        var encoded: [UInt8] = []
        repeat { encoded.insert(UInt8(length & 255), at: 0); length >>= 8 } while length > 0
        return Data([tag] + (bytes.count < 128 ? [UInt8(bytes.count)] : [0x80 | UInt8(encoded.count)] + encoded)) + bytes
    }
    private static func integer(_ value: Data) -> Data {
        var value = value
        while value.count > 1 && value.first == 0 { value.removeFirst() }
        if let first = value.first, first & 0x80 != 0 { value.insert(0, at: 0) }
        return der(2, value)
    }
    static func validateIDToken(_ token: String, clientID: String, nonce: String, session: URLSession) async throws -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any],
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String else { throw EngineError.unauthorized }
        let (data, response) = try await HTTP.data(from: URL(string: "https://auth.openai.com/.well-known/jwks.json")!, session: session)
        try HTTP.validate(response)
        guard let jwks = try JSONSerialization.jsonObject(with: data) as? [String: Any], let keys = jwks["keys"] as? [[String: Any]],
              let key = keys.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
              let n = key["n"] as? String, let e = key["e"] as? String else { throw EngineError.unauthorized }
        let publicData = try der(0x30, integer(decode(n)) + integer(decode(e)))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        guard let publicKey = SecKeyCreateWithData(publicData as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, try decode(parts[2]) as CFData, nil),
              let claims = try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any] else { throw EngineError.unauthorized }
        return try validateClaims(claims, clientID: clientID, nonce: nonce)
    }
    static func validateClaims(_ claims: [String: Any], clientID: String, nonce: String, now: Date = Date()) throws -> String {
        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard claims["iss"] as? String == "https://auth.openai.com", audience.contains(clientID),
              audience.count == 1 || claims["azp"] as? String == clientID,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970,
              let issued = claims["iat"] as? Double, issued <= now.timeIntervalSince1970 + 5,
              (claims["nbf"] as? Double ?? 0) <= now.timeIntervalSince1970 + 5,
              claims["nonce"] as? String == nonce, let subject = claims["sub"] as? String, !subject.isEmpty else { throw EngineError.unauthorized }
        return subject
    }
}

public struct LoopbackChatGPTAuthorization: ChatGPTBrowserAuthorizing {
    public init() {}
    public func authorize(parameters: [String: String]) async throws -> (callback: URL, redirectURI: String) {
        let listener = try OAuthLoopbackListener()
        defer { listener.stop() }
        var parameters = parameters
        parameters["redirect_uri"] = listener.redirectURI
        var components = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw EngineError.unauthorized }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw EngineError.notConfigured("Open your default browser to sign in") }
        let callback = try await listener.callback(expectedState: parameters["state"] ?? "")
        return (callback, listener.redirectURI)
    }
}

private final class OAuthLoopbackListener: @unchecked Sendable {
    let socketFD: Int32
    let redirectURI: String
    let lock = NSLock()
    var stopped = false
    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EngineError.network("Cannot create sign-in listener") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); throw EngineError.network("Cannot bind sign-in listener") }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let queried = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        }
        guard queried == 0 else { close(fd); throw EngineError.network("Cannot query sign-in listener") }
        socketFD = fd
        redirectURI = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/auth/callback"
    }
    func stop() { lock.withLock { stopped = true } }
    deinit { close(socketFD) }
    func callback(expectedState: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try self.receive(expectedState: expectedState)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.stop() }
    }
    private func receive(expectedState: String) throws -> URL {
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if lock.withLock({ stopped }) { throw CancellationError() }
            var descriptor = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 250) > 0 else { continue }
            let client = accept(socketFD, nil, nil)
            guard client >= 0 else { continue }
            defer { close(client) }
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var bytes = [UInt8](repeating: 0, count: 2048)
            var received = Data()
            let requestDeadline = Date().addingTimeInterval(3)
            while !received.contains(10), received.count < 8192, Date() < requestDeadline {
                if lock.withLock({ stopped }) { throw CancellationError() }
                let count = recv(client, &bytes, bytes.count, 0)
                guard count > 0 else { break }
                received.append(contentsOf: bytes.prefix(count))
            }
            guard received.contains(10), received.count < 8192 else { continue }
            let line = String(decoding: received, as: UTF8.self).components(separatedBy: "\r\n")[0]
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/auth/callback?"),
                  let callback = URL(string: redirectURI + String(parts[1].dropFirst("/auth/callback".count))),
                  URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value == expectedState else {
                let response = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = response.withCString { send(client, $0, strlen($0), 0) }; continue
            }
            let body = "Sign-in received. You can return to Glossa."
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            _ = response.withCString { send(client, $0, strlen($0), 0) }
            return callback
        }
        throw EngineError.timeout
    }
}
