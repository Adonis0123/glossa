// Run after Sparkle has verified the feed signature. Check that the public key
// shipped to users verifies these exact ZIP bytes and that the release matches.
import CryptoKit
import Foundation

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 5 else { stop("Expected Info.plist, appcast.xml, ZIP and owner/repository.") }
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
    print("Verified Glossa \(version) (\(build)), macOS \(minimum), \(bytes.count) bytes.")
} catch {
    stop("Could not verify release inputs. Check the plist, XML and public key.")
}
