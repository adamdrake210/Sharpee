import Foundation
import Security

/// Secrets (API keys) kept in the login Keychain, one per service name, e.g.
/// "VideoEditor.AnthropicAPIKey". The Keychain keeps them encrypted, not in the app's settings.
nonisolated enum Keychain {
    /// Test switch `-noKeychain YES`: act as if no keys are saved and save nothing, so a test
    /// copy of the app never touches (or asks about) the real Keychain.
    private static var testsSkipKeychain: Bool {
        #if DEBUG
        UserDefaults.app.bool(forKey: "noKeychain")
        #else
        false
        #endif
    }

    /// The saved text, or nil if there's none.
    static func read(_ service: String) -> String? {
        if testsSkipKeychain { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    /// Saves the text (or removes it when empty).
    static func save(_ service: String, _ value: String) {
        if testsSkipKeychain { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
