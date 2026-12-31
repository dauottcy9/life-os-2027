import UIKit
import Security

/// Local, opt-in storage for a personally supplied value. The caller must never
/// return get() to a web view. Expose only a Boolean presence check to the UI.
@MainActor
enum NovaVault {
    private static let service = (Bundle.main.bundleIdentifier ?? "LifeOS") + ".NovaVault.v1"
    private static var prompting = false
    private static var credential: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
         kSecAttrAccount as String:"personal", kSecAttrSynchronizable as String:false]
    }
    static func get() -> String? {
        var query = credential
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 16_384, let value = String(data: data, encoding: .utf8),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        let fields: [String:Any] = [kSecValueData as String:data,
                                    kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let code = SecItemUpdate(credential as CFDictionary, fields as CFDictionary)
        if code == errSecItemNotFound {
            let item = credential.merging(fields) { _, rhs in rhs }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
        } else if code != errSecSuccess { throw Failure.keychain }
    }

    private static func remove(_ query: [String:Any]) throws {
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw Failure.keychain }
    }

    static func erase() throws {
        try remove(credential)
    }

    static func prompt(in presenter: UIViewController) async throws -> Bool {
        guard !prompting, presenter.presentedViewController == nil,
              presenter.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
        else { throw Failure.presentation }
        prompting = true
        defer { prompting = false }
        let alert = UIAlertController(title: "Clé personnelle",
            message: "Life OS conservera cette clé dans le trousseau de cet iPad. Les fonctions en ligne envoient le texte ou l’audio à OpenAI. Les appels à l’API peuvent être facturés.",
            preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Clé API OpenAI"
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.smartInsertDeleteType = .no
            field.keyboardType = .asciiCapable
        }
        let result: Bool = try await withCheckedThrowingContinuation { continuation in
            alert.addAction(UIAlertAction(title: "Annuler", style: .cancel) { [weak alert] _ in
                alert?.textFields?.first?.text = nil
                continuation.resume(returning: false)
            })
            alert.addAction(UIAlertAction(title: "Enregistrer", style: .default) { [weak alert] _ in
                guard let field = alert?.textFields?.first, let text = field.text else {
                    continuation.resume(returning: false)
                    return
                }
                field.text = nil
                do {
                    try save(Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
                    continuation.resume(returning: true)
                } catch { continuation.resume(throwing: error) }
            })
            presenter.present(alert, animated: true)
        }
        return result
    }

    private enum Failure: LocalizedError {
        case keychain, presentation, invalid
        var errorDescription: String? {
            switch self {
            case .keychain: return "Déverrouille l’iPad pour accéder au trousseau."
            case .presentation: return "Reviens dans Life OS pour saisir la clé."
            case .invalid: return "Clé non enregistrée. Vérifie ta saisie."
            }
        }
    }
}
