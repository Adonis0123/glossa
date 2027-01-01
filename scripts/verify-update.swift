// WHY: A signed feed alone does not verify the ZIP against the public key shipped to users.
import CryptoKit
import Foundation

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func verifyDelta(_ item: XMLElement, from previous: String?, app: String, build: String, version: String,
                 repo: String, feed: URL, archiveSize: Int, key: Curve25519.Signing.PublicKey) throws {
    let groups = item.children?.compactMap { $0 as? XMLElement }.filter { $0.localName == "deltas" } ?? []
    guard !groups.isEmpty else {
        if let previous {
            let patch = feed.deletingLastPathComponent().appendingPathComponent("\(app)\(build)-\(previous).delta")
            guard !FileManager.default.fileExists(atPath: patch.path) else { stop("Unreferenced delta in staging.") }
        }
        return
    }
    guard groups.count == 1, groups[0].uri == "http://www.andymatuschak.org/xml-namespaces/sparkle",
          groups[0].elements(forName: "enclosure").count == 1,
          let entry = groups[0].elements(forName: "enclosure").first,
          let previous, let old = UInt64(previous), let current = UInt64(build), old < current,
          entry.attribute(forName: "sparkle:deltaFrom")?.stringValue == previous
    else { stop("Unexpected delta or invalid source build.") }
    let name = "\(app)\(build)-\(previous).delta"
    let file = feed.deletingLastPathComponent().appendingPathComponent(name)
    let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard properties.isRegularFile == true, properties.isSymbolicLink != true,
          let count = properties.fileSize, count > 0, count < archiveSize,
          entry.attribute(forName: "length")?.stringValue == String(count),
          let base = URL(string: "https://github.com/\(repo)/releases/download/v\(version)/"),
          entry.attribute(forName: "url")?.stringValue == base.appendingPathComponent(name).absoluteString,
          let signature = entry.attribute(forName: "sparkle:edSignature")?.stringValue.flatMap({ Data(base64Encoded: $0) }),
          key.isValidSignature(signature, for: try Data(contentsOf: file, options: .mappedIfSafe))
    else { stop("Delta metadata or signature mismatch.") }
}

let args = CommandLine.arguments
guard (5...6).contains(args.count) else { stop("Expected Info.plist, appcast.xml, ZIP, repository and optional prior build.") }
do {
    let info = try Data(contentsOf: URL(fileURLWithPath: args[1]))
    guard let plist = try PropertyListSerialization.propertyList(from: info, options: [], format: nil) as? [String: Any],
          let build = plist["CFBundleVersion"] as? String,
          let version = plist["CFBundleShortVersionString"] as? String,
          let minimum = plist["LSMinimumSystemVersion"] as? String,
          let encoded = plist["SUPublicEDKey"] as? String, let data = Data(base64Encoded: encoded),
          plist["SURequireSignedFeed"] as? Bool == true,
          plist["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
          plist["SUFeedURL"] as? String == "https://github.com/\(args[4])/releases/latest/download/appcast.xml"
    else { stop("Verify the release repository, public key and signed feed options.") }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: data)
    let feed = try XMLDocument(contentsOf: URL(fileURLWithPath: args[2]), options: [.nodeLoadExternalEntitiesNever])
    let items = try feed.nodes(forXPath: "/rss/channel/item")
    let url = URL(fileURLWithPath: args[3])
    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    let name = "Glossa-\(version).zip"
    guard items.count == 1, let item = items.first as? XMLElement,
          item.elements(forName: "sparkle:version").first?.stringValue == build,
          item.elements(forName: "sparkle:shortVersionString").first?.stringValue == version,
          item.elements(forName: "sparkle:minimumSystemVersion").first?.stringValue == minimum,
          item.elements(forName: "enclosure").count == 1,
          let enclosure = item.elements(forName: "enclosure").first, url.lastPathComponent == name,
          enclosure.attribute(forName: "url")?.stringValue == "https://github.com/\(args[4])/releases/download/v\(version)/\(name)",
          enclosure.attribute(forName: "length")?.stringValue == String(bytes.count),
          let signature = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue.flatMap({ Data(base64Encoded: $0) })
    else { stop("Feed metadata does not match the release build. Recreate the ZIP and appcast.") }
    guard key.isValidSignature(signature, for: bytes) else {
        stop("ZIP signature mismatch. Check the archive and Sparkle key pair.")
    }
    if args.last != "--archive-only" {
        try verifyDelta(item, from: args.count == 6 ? args[5] : nil, app: "Glossa", build: build, version: version,
                        repo: args[4], feed: URL(fileURLWithPath: args[2]), archiveSize: bytes.count, key: key)
    }
    print("Verified Keyling \(version) (\(build)), macOS \(minimum), \(bytes.count) bytes.")
} catch {
    stop("Could not verify release inputs. Check the plist, XML and public key.")
}
