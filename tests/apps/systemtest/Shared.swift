// What SystemTest and its widget share: a word in the app group's file and defaults, and in the keychain.
import Foundation
import Security

enum Shared {
  private static let group = "group.com.tabonx.skyroom.systemtest"
  private static let file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)!.appending(path: "word")
  private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "word"]

  static func write(_ word: String) {
    try! Data(word.utf8).write(to: file)
    UserDefaults(suiteName: group)!.set(word, forKey: "word")
    SecItemDelete(item as CFDictionary)
    SecItemAdd(item.merging([kSecValueData: Data(word.utf8)]) { $1 } as CFDictionary, nil)
  }

  static func read() -> String {
    var data: CFTypeRef?
    SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &data)
    return ["file " + ((try? String(contentsOf: file, encoding: .utf8)) ?? "-"),
            "defaults " + (UserDefaults(suiteName: group)!.string(forKey: "word") ?? "-"),
            "keychain " + ((data as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "-")].joined(separator: ", ")
  }
}
