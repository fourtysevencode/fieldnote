import CryptoKit
import Foundation

// Run from the repository root. Keep a private backup of the signing key.
let keyURL = URL(fileURLWithPath: ".git/fieldnote-release-signing.key")
let publicURL = URL(fileURLWithPath: "Resources/UpdateSigningKey.txt")
let arguments = Array(CommandLine.arguments.dropFirst())

if arguments == ["--initialize"] {
    let key = Curve25519.Signing.PrivateKey()
    let descriptor = open(keyURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: key.rawRepresentation)
    try handle.close()
    try (key.publicKey.rawRepresentation.base64EncodedString() + "\n").write(to: publicURL, atomically: true, encoding: .utf8)
} else if arguments.count == 1 {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyURL))
    let expected = try String(contentsOf: publicURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard key.publicKey.rawRepresentation.base64EncodedString() == expected else {
        fatalError("The private key does not match Fieldnote’s update verification key.")
    }
    let archive = URL(fileURLWithPath: arguments[0])
    let signature = try key.signature(for: Data(contentsOf: archive, options: .mappedIfSafe))
    try signature.write(to: archive.appendingPathExtension("sig"), options: .atomic)
} else {
    print("Usage: swift Tools/sign-release.swift --initialize | <release-archive.zip>")
    exit(2)
}
