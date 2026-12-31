// The key that signs BloodFlow's release data. It lives in this Mac's login keychain and is never shown here.
//
//   release-key new      makes the key; refuses when there is one already
//   release-key public   prints the public half, for src/update/trust.blood
//   release-key sign     signs what comes in and prints the signature
//
// key.sh builds and runs this. The keychain entry holds the private half as base64 text, so that it can be copied to a
// safe place by hand and put back the same way; see docs/releasing.md.
import CryptoKit
import Foundation
import Security

let entry: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "BloodFlow release key",
    kSecAttrAccount: "bloodflow",
]

func die(_ text: String) -> Never {
    FileHandle.standardError.write(Data("release-key: \(text)\n".utf8))
    exit(1)
}

func readKey() -> P256.Signing.PrivateKey? {
    var query = entry
    query[kSecReturnData] = true
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = found as? Data, let text = String(data: data, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? P256.Signing.PrivateKey(rawRepresentation: raw)
    else { die("the key in the keychain cannot be read (\(status))") }
    return key
}

func theKey() -> P256.Signing.PrivateKey { readKey() ?? { die("there is no key in this Mac's keychain") }() }

switch CommandLine.arguments.dropFirst().first {
case "new":
    if readKey() != nil { die("there is a key already") }
    var add = entry
    add[kSecAttrLabel] = "BloodFlow release key"
    add[kSecAttrComment] = "Signs BloodFlow's update data. Keep a copy: without it the apps out there take no more updates."
    add[kSecValueData] = Data(P256.Signing.PrivateKey().rawRepresentation.base64EncodedString().utf8)
    let status = SecItemAdd(add as CFDictionary, nil)
    if status != errSecSuccess { die("the keychain did not take the key (\(status))") }
    print(theKey().publicKey.x963Representation.base64EncodedString())
case "public":
    print(theKey().publicKey.x963Representation.base64EncodedString())
case "sign":
    let text = FileHandle.standardInput.readDataToEndOfFile()
    guard !text.isEmpty, let signature = try? theKey().signature(for: text) else { die("nothing was signed") }
    print(signature.rawRepresentation.base64EncodedString())
default:
    die("use new, public or sign")
}
