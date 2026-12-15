// MIT License - Copyright (c) fintonlabs.com
import Foundation
import Security
import StrataCore

/// Passwords and key passphrases the person asked to keep, in the Mac's Keychain. Filed by server and by ssh's exact
/// question, so one server can never be given the answer to another's.
enum ServerSecrets {
    private static var service: String {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["STRATA_KEYCHAIN"] { return s }
        #endif
        return "com.fintonlabs.strata.ssh"
    }
    private static func item(_ host: String, _ question: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: host + "\n" + question]
    }
    static func get(_ host: String, _ question: String) -> String? {
        var q = item(host, question), out: CFTypeRef?; q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ host: String, _ question: String, _ secret: String?) {
        SecItemDelete(item(host, question) as CFDictionary)
        guard let s = secret, !s.isEmpty else { return }
        var q = item(host, question)
        q[kSecValueData as String] = Data(s.utf8); q[kSecAttrLabel as String] = "Strata: \(host)"
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func forget(_ host: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let all = out as? [[String: Any]] else { return }
        for a in all.compactMap({ $0[kSecAttrAccount as String] as? String }) where a.hasPrefix(host + "\n") {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: a] as CFDictionary)
        }
    }
    static let vault = Vault(get: { get($0, $1) }, set: { set($0, $1, $2) })
}
