// Signs a release zip so MenuStack's updater can tell it came from the maintainer, not just from GitHub.
//
//   swift tools/sign_release.swift generate            create the key (once) and print the public key
//   swift tools/sign_release.swift sign <zip> <sha256>  write <zip>.sig
//
// The private key is read from $MENUSTACK_SIGNING_KEY (base64) or ~/.config/runtuck/menustack-signing.key.
// Never commit it. The public key is ReleaseCheck.publicKey in Source/Logic.swift.

import CryptoKit
import Foundation

let keyFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/runtuck/menustack-signing.key")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    let text: String
    if let env = ProcessInfo.processInfo.environment["MENUSTACK_SIGNING_KEY"], !env.isEmpty {
        text = env
    } else if let file = try? String(contentsOf: keyFile, encoding: .utf8) {
        text = file
    } else {
        fail("No signing key: set MENUSTACK_SIGNING_KEY or create \(keyFile.path) with `generate`.")
    }
    guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("The signing key is not valid.") }
    return key
}

/// Must match ReleaseCheck.signedMessage in Source/Logic.swift.
func message(fileName: String, sha256: String) -> Data {
    Data("menustack-release-v1\n\(fileName)\n\(sha256.lowercased())\n".utf8)
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "generate":
    if FileManager.default.fileExists(atPath: keyFile.path) { fail("\(keyFile.path) already exists; not replacing it.") }
    let key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    FileManager.default.createFile(atPath: keyFile.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                   attributes: [.posixPermissions: 0o600])
    print("Private key: \(keyFile.path) (back it up somewhere safe)")
    print("Public key:  \(key.publicKey.rawRepresentation.base64EncodedString())")
case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    let rest = Array(args.dropFirst())
    guard rest.count == 2 else { fail("usage: sign <zip> <sha256 hex>") }
    let zip = URL(fileURLWithPath: rest[0])
    let signature = try loadKey().signature(for: message(fileName: zip.lastPathComponent, sha256: rest[1]))
    try Data(signature.base64EncodedString().utf8).write(to: URL(fileURLWithPath: zip.path + ".sig"))
    print("Signed \(zip.lastPathComponent)")
default:
    fail("usage: sign_release.swift generate | public | sign <zip> <sha256>")
}
