// Synthetic pattern fixtures only; not part of the Xcode targets.
import Foundation
import CryptoKit
import Security

func testPatterns(data: Data, trust: SecTrust) {
    // ruleid: swift-cleartext-url
    _ = URL(string: "http://example.invalid/data")
    // ok: swift-cleartext-url
    _ = URL(string: "https://example.invalid/data")
    // ruleid: swift-manual-server-trust
    _ = URLCredential(trust: trust)
    // ruleid: swift-insecure-digest
    _ = Insecure.MD5.hash(data: data)
    // ok: swift-insecure-digest
    _ = SHA256.hash(data: data)
    // ruleid: swift-keychain-always-accessible
    _ = kSecAttrAccessibleAlways
    // ok: swift-keychain-always-accessible
    _ = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
}
