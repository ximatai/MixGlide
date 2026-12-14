// Offline verifier for the single signed update published by MixGlide.
// Run from the repository root. No login Keychain or developer account needed.
import CryptoKit
import Foundation

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8))
    exit(1)
}

func read(_ path: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
}

func plist(_ path: String) throws -> [String: Any] {
    guard let dictionary = try PropertyListSerialization.propertyList(from: read(path), format: nil) as? [String: Any]
    else { fail("Invalid plist at \(path)") }
    return dictionary
}

// Sparkle 2.10 signs the exact bytes preceding the trailing signature comment.
// Verify those bytes before parsing any XML, including the previous Pages feed.
func signedItem(_ data: Data, key: Curve25519.Signing.PublicKey) throws -> XMLElement {
    let marker = Data("<!-- sparkle-signatures:\nedSignature: ".utf8)
    guard let range = data.range(of: marker, options: .backwards),
          let trailer = String(data: data[range.upperBound...], encoding: .utf8),
          let encoded = trailer.split(separator: "\n").first,
          trailer == "\(encoded)\nlength: \(range.lowerBound)\n-->\n",
          let signature = Data(base64Encoded: String(encoded)),
          key.isValidSignature(signature, for: data[..<range.lowerBound]) else {
        fail("Invalid appcast signature or length")
    }
    let document = try XMLDocument(data: data[..<range.lowerBound], options: .nodeLoadExternalEntitiesNever)
    guard let root = document.rootElement(), root.name == "rss",
          root.namespace(forPrefix: "sparkle")?.stringValue == "http://www.andymatuschak.org/xml-namespaces/sparkle",
          root.elements(forName: "channel").count == 1,
          let items = root.elements(forName: "channel").first?.elements(forName: "item"), items.count == 1
    else { fail("Expected one Sparkle channel and one release") }
    return items[0]
}

func field(_ element: XMLElement, _ name: String) -> String {
    let values = element.elements(forName: "sparkle:" + name)
    guard values.count == 1, let value = values.first?.stringValue else { fail("Missing or repeated \(name)") }
    return value
}

func verify() throws {
    let args = CommandLine.arguments
    guard (2...3).contains(args.count) else { fail("Usage: swift scripts/verify-appcast.swift PACKAGE_DIR [PREVIOUS_XML]") }
    let source = try plist("Info.plist")
    guard let encoded = try plist("scripts/updates.plist")["SUPublicEDKey"] as? String,
          let rawKey = Data(base64Encoded: encoded),
          let version = source["CFBundleShortVersionString"] as? String,
          let build = source["CFBundleVersion"] as? String, let number = Int(build), number > 0
    else { fail("Invalid release configuration") }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
    let data = try read(args[1] + "/appcast.xml")
    let item = try signedItem(data, key: key)
    let image = "MixGlide-\(version)-arm64.dmg"
    let download = "https://github.com/ximatai/MixGlide/releases/download/v\(version)/\(image)"
    guard field(item, "version") == build, field(item, "shortVersionString") == version,
          field(item, "minimumSystemVersion") == source["LSMinimumSystemVersion"] as? String,
          field(item, "hardwareRequirements") == "arm64",
          item.elements(forName: "enclosure").count == 1,
          let file = item.elements(forName: "enclosure").first,
          file.attribute(forName: "url")?.stringValue == download,
          let signed = file.attribute(forName: "sparkle:edSignature")?.stringValue,
          let signature = Data(base64Encoded: signed)
    else { fail("Appcast does not describe the current arm64 release") }
    let dmg = try read(args[1] + "/" + image)
    guard file.attribute(forName: "length")?.stringValue == String(dmg.count),
          key.isValidSignature(signature, for: dmg) else { fail("Invalid DMG signature or length") }
    if args.count == 3 {
        let previous = try read(args[2])
        let old = try signedItem(previous, key: key)
        guard let prior = Int(field(old, "version")),
              data == previous || (number > prior && version.compare(field(old, "shortVersionString"), options: .numeric) == .orderedDescending)
        else { fail("Version and build must increase for a new feed") }
    }
    print("PASS: signed MixGlide \(version) (\(build)) feed, download URL and DMG")
}

do { try verify() } catch { fail(error.localizedDescription) }
