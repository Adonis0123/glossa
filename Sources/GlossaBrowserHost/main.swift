import Darwin
import Foundation
import GlossaCore

private enum IPCConnectResult {
    case response(BrowserIPCResponse)
    case unavailable
    case failed(String)
}

private func darwinUserTempDirectory() -> URL? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
    guard length > 0, length < buffer.count else { return nil }
    let path = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    return URL(fileURLWithPath: path, isDirectory: true)
}

private func readFD(_ fd: Int32, maxBytes: Int) throws -> Data {
    var buffer = [UInt8](repeating: 0, count: maxBytes)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress, maxBytes)
        }
        if count > 0 {
            return Data(buffer.prefix(count))
        }
        if count == 0 {
            return Data()
        }
        if errno == EINTR {
            continue
        }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func writeAll(_ fd: Int32, data: Data) -> Bool {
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

private func writeNativeResponse(_ response: BrowserIPCResponse) {
    guard let payload = try? JSONEncoder().encode(response) else { return }
    let framed = NativeMessageFraming.encode(payload)
    _ = writeAll(STDOUT_FILENO, data: framed)
}

private func configureSocket(_ fd: Int32, timeoutSeconds: Int) {
    var noSigPipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
}

private func sendIPC(_ command: BrowserIPCCommand, to socketPath: String) -> IPCConnectResult {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return .unavailable }
    defer { Darwin.close(fd) }
    configureSocket(fd, timeoutSeconds: 3)

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count < maxLen else { return .failed("IPC socket path is too long.") }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: pathBytes)
        raw[pathBytes.count] = 0
    }
    let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
    let connected = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, addrLen)
        }
    }
    guard connected == 0 else {
        let code = errno
        if code == ENOENT || code == ECONNREFUSED { return .unavailable }
        return .failed("Could not connect to Keyling IPC.")
    }

    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
        return .failed("IPC peer verification failed.")
    }

    guard let payload = try? JSONEncoder().encode(command) else {
        return .failed("Could not encode IPC command.")
    }
    let framed = NativeMessageFraming.encode(payload)
    guard writeAll(fd, data: framed) else {
        return .failed("Failed writing IPC request to Keyling.")
    }

    do {
        guard let replyData = try NativeMessageFraming.readMessage(
            maxBytes: BrowserNativeMessaging.maxIPCMessageBytes,
            readChunk: { try readFD(fd, maxBytes: $0) }
        ) else {
            return .failed("Keyling closed the IPC connection without replying.")
        }
        let reply = try JSONDecoder().decode(BrowserIPCResponse.self, from: replyData)
        return .response(reply)
    } catch {
        return .failed("Malformed IPC response from Keyling.")
    }
}

private func enclosingAppBundleURL() -> URL? {
    let rawExecutable = Bundle.main.executableURL ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }
    guard let exeURL = rawExecutable?.resolvingSymlinksInPath().standardizedFileURL else { return nil }
    let macOSDir = exeURL.deletingLastPathComponent()
    let contentsDir = macOSDir.deletingLastPathComponent()
    let appURL = contentsDir.deletingLastPathComponent()
    guard macOSDir.lastPathComponent == "MacOS",
          contentsDir.lastPathComponent == "Contents",
          appURL.pathExtension == "app" else {
        return nil
    }
    return appURL
}

private func bundleShortVersion(appURL: URL?) -> String {
    guard let appURL,
          let bundle = Bundle(url: appURL),
          let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
          !version.isEmpty else {
        return "0.0.0"
    }
    return version
}

private func launchAppSilently(_ appURL: URL) -> Bool {
    // WHY: Launch via Launch Services so Glossa starts with ppid == 1 and never receives user text in argv.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-g", appURL.path, "--args", "--silent-tray"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

private func dispatchOrLaunch(
    _ command: BrowserIPCCommand,
    socketPath: String,
    appURL: URL?,
    appVersion: String
) -> BrowserIPCResponse {
    switch sendIPC(command, to: socketPath) {
    case .response(let reply):
        return reply
    case .failed(let message):
        return .failure(message)
    case .unavailable:
        if case .ping = command {
            return .pong(running: false, version: appVersion)
        }
    }

    guard let appURL, launchAppSilently(appURL) else {
        return .failure("Could not launch Keyling.")
    }

    let deadline = Date().addingTimeInterval(5.0)
    while Date() < deadline {
        usleep(50_000)
        switch sendIPC(command, to: socketPath) {
        case .response(let reply):
            return reply
        case .failed(let message):
            return .failure(message)
        case .unavailable:
            continue
        }
    }
    return .failure("Could not reach Keyling.")
}

signal(SIGPIPE, SIG_IGN)
BrowserNativeMessaging.cleanupStaleTempImages()

let appURL = enclosingAppBundleURL()
let appVersion = bundleShortVersion(appURL: appURL)
let socketPath = BrowserNativeMessaging.socketURL(fallbackTempDirectory: darwinUserTempDirectory()).path

while true {
    let rawMessage: Data?
    do {
        rawMessage = try NativeMessageFraming.readMessage(
            maxBytes: BrowserNativeMessaging.maxNativeMessageBytes,
            readChunk: { try readFD(STDIN_FILENO, maxBytes: $0) }
        )
    } catch NativeMessageFraming.FramingError.messageTooLarge {
        writeNativeResponse(.failure("Native message exceeds the maximum allowed size."))
        exit(1)
    } catch {
        writeNativeResponse(.failure("Unexpected end of native message stream."))
        exit(1)
    }

    guard let message = rawMessage else {
        break
    }

    let response = BrowserNativeMessaging.handleNativeRequest(
        message,
        version: appVersion,
        isAppRunning: { false },
        dispatch: { command in
            dispatchOrLaunch(command, socketPath: socketPath, appURL: appURL, appVersion: appVersion)
        }
    )
    writeNativeResponse(response)
}
