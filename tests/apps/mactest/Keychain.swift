// What an app keeps in the keychain (tests/checks/mac-keychain.sh).
import Foundation
import Security

@objc(Keychain) final class Keychain: NSObject {
  // The status and what was found. The keys are those of the constants: "class", "svce", "nleg"...
  @objc static func add(_ item: [String: Any]) -> String {
    "\(SecItemAdd(query(item), nil))"
  }
  @objc static func find(_ item: [String: Any]) -> String {
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query(["r_Data": true].merging(item) { $1 }), &found)
    let values = found as? [Data] ?? [found as? Data].compactMap { $0 }
    return ([String(status)] + values.map { String(decoding: $0, as: UTF8.self) }).joined(separator: " ")
  }
  @objc static func update(_ item: [String: Any], to changes: [String: Any]) -> String {
    "\(SecItemUpdate(query(item), query(changes)))"
  }
  @objc static func delete(_ item: [String: Any]) -> String {
    "\(SecItemDelete(query(item)))"
  }
  private static func query(_ item: [String: Any]) -> CFDictionary {
    var query = item
    query["v_Data"] = (item["v_Data"] as? String).map { Data($0.utf8) }
    return query as CFDictionary
  }

  // Makes a key that stays, finds it by its tag and signs with it; with the flag of the data protection keychain or without it.
  @objc static func key(_ protected: NSNumber?) -> String {
    let tag = Data("key \(protected?.stringValue ?? "")".utf8), message = Data("message".utf8) as CFData
    let flag = protected.map { [kSecUseDataProtectionKeychain: $0] as [CFString: Any] } ?? [:]
    var error: Unmanaged<CFError>?
    let kind: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256].merging(flag) { $1 }
    guard SecKeyCreateRandomKey(kind as CFDictionary, &error) != nil else {
      return "no key for now: \(error!.takeRetainedValue())"
    }
    let stays: [CFString: Any] = [kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag] as [CFString: Any]]
    guard let made = SecKeyCreateRandomKey(kind.merging(stays) { $1 } as CFDictionary, &error) else {
      return "not made: \(error!.takeRetainedValue())"
    }
    let item: [CFString: Any] = [kSecClass: kSecClassKey, kSecAttrApplicationTag: tag].merging(flag) { $1 }
    var found: CFTypeRef?
    let status = SecItemCopyMatching(item.merging([kSecReturnRef: true]) { $1 } as CFDictionary, &found)
    guard status == errSecSuccess, let signature = SecKeyCreateSignature(found as! SecKey, .ecdsaSignatureMessageX962SHA256, message, &error) else {
      return "not found: \(status)"
    }
    let verified = SecKeyVerifySignature(SecKeyCopyPublicKey(made)!, .ecdsaSignatureMessageX962SHA256, message, signature, &error)
    return "verified \(verified), deleted \(SecItemDelete(item as CFDictionary))"
  }

  // The functions that know only the user's keychains.
  @objc static func ofTheUser() -> String {
    var keychain: SecKeychain?, length: UInt32 = 0, data: UnsafeMutableRawPointer?
    let added = SecKeychainAddGenericPassword(nil, 7, "mactest", 7, "mactest", 1, "x", nil)
    let found = SecKeychainFindGenericPassword(nil, 7, "mactest", 7, "mactest", &length, &data, nil)
    return "added \(added == 0), found \(found == 0), \(SecKeychainCopyDefault(&keychain))"
  }
}
