// Checks a Sparkle EdDSA signature against a public key, with CryptoKit, which every Mac that
// can build a release has (macOS's own OpenSSL cannot verify Ed25519). scripts/appcast.sh runs it.
//
//   xcrun swift scripts/verify-update.swift <public key, base64> <signature, base64> <file>
//
// Exits 0 when the signature is the file's under that key, 1 when it is not, 2 on bad input.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let keyData = Data(base64Encoded: arguments[1]),
      let signature = Data(base64Encoded: arguments[2]),
      let file = FileManager.default.contents(atPath: arguments[3]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
else {
    FileHandle.standardError.write(Data("usage: verify-update.swift <public key> <signature> <file>, all readable\n".utf8))
    exit(2)
}
exit(key.isValidSignature(signature, for: file) ? 0 : 1)
