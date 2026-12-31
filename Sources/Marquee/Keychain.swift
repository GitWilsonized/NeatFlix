import Foundation
import Security

/// Stores API keys and the OpenSubtitles login in the macOS Keychain.
/// Everything lives in ONE Keychain item (a small JSON dictionary), so macOS asks at most once per launch
/// instead of once per value. Older builds kept four separate items; those are copied over the first time.
enum Keychain {
    private static let service = "com.steveo.marquee"
    private static let combinedAccount = "credentials"
    private static let legacyAccounts = ["tmdb", "opensubtitles", "opensubtitles-user", "opensubtitles-password"]

    /// In-memory copy so the Keychain is read once per launch
    private static var cache: [String: String]?

    static func get(_ account: String) -> String {
        load()[account] ?? ""
    }

    static func set(_ account: String, _ value: String) {
        var all = load()
        if value.isEmpty { all.removeValue(forKey: account) } else { all[account] = value }
        guard all != cache else { return }
        cache = all
        write(all)
    }

    // MARK: Storage

    private static func load() -> [String: String] {
        if let cache { return cache }
        if let data = read(combinedAccount),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            cache = dict
            return dict
        }
        // First launch after the upgrade: gather the old separate items into the combined one
        var migrated: [String: String] = [:]
        for account in legacyAccounts {
            if let d = read(account), !d.isEmpty { migrated[account] = String(decoding: d, as: UTF8.self) }
        }
        cache = migrated
        if !migrated.isEmpty { write(migrated) }
        return migrated
    }

    private static func read(_ account: String) -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func write(_ dict: [String: String]) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: combinedAccount
        ]
        guard let data = try? JSONEncoder().encode(dict) else { return }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecAttrLabel as String] = "Marquee (TMDB and OpenSubtitles)"
            add[kSecValueData as String] = data
            _ = SecItemAdd(add as CFDictionary, nil)
        }
    }
}
