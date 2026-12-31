import CryptoKit
import Foundation

func verifyUpdate(directory: URL, version: String, build: String, repository: String) throws {
    let archiveName = "VoiceApp-\(version).zip"
    let archive = try Data(contentsOf: directory.appendingPathComponent(archiveName), options: .mappedIfSafe)
    let appcast = try XMLDocument(contentsOf: directory.appendingPathComponent("appcast.xml"), options: .nodeLoadExternalEntitiesNever)
    let items = try appcast.nodes(forXPath: "/rss/channel/item")
    guard items.count == 1, let item = items.first as? XMLElement,
          item.elements(forName: "sparkle:version").first?.stringValue == build,
          item.elements(forName: "sparkle:shortVersionString").first?.stringValue == version,
          let enclosure = item.elements(forName: "enclosure").first,
          enclosure.attribute(forName: "url")?.stringValue == "https://github.com/\(repository)/releases/download/v\(version)/\(archiveName)",
          enclosure.attribute(forName: "length")?.stringValue == String(archive.count),
          let encoded = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
          let signature = Data(base64Encoded: encoded) else {
        throw VerificationError("The Sparkle feed does not match the release archive.")
    }

    let plist = try Data(contentsOf: directory.appendingPathComponent("../VoiceApp.app/Contents/Info.plist"))
    guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
          info["SUFeedURL"] as? String == "https://github.com/\(repository)/releases/latest/download/appcast.xml",
          let encodedKey = info["SUPublicEDKey"] as? String,
          encodedKey == "iL8Hlm68zbYN6KEtbjXg6z9JAw8Ul7uY2KsqmA441Vc=",
          let key = Data(base64Encoded: encodedKey),
          try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(signature, for: archive) else {
        throw VerificationError("The packaged app cannot verify this update.")
    }
}

struct VerificationError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

do {
    let arguments = CommandLine.arguments
    guard arguments.count == 5 else {
        throw VerificationError("Usage: verify-update.swift directory version build repository")
    }
    try verifyUpdate(directory: URL(fileURLWithPath: arguments[1], isDirectory: true),
                     version: arguments[2], build: arguments[3], repository: arguments[4])
    print("Verified Sparkle feed, archive and signature for build \(arguments[3]).")
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
