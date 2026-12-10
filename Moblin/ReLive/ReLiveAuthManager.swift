import Foundation
import Security

let reLiveAPIURL = "https://buzzershot.reelive.de"

@MainActor
class ReLiveAuthManager: ObservableObject {
    static let shared = ReLiveAuthManager()

    @Published var isLoggedIn: Bool = false
    @Published var token: String? = nil
    @Published var selectedTable: ReLiveTable? = nil

    private let tokenKey = "reelive_auth_token"

    init() {
        if let stored = loadToken() {
            self.token = stored
            self.isLoggedIn = true
        }
    }

    func login(email: String, password: String) async throws {
        guard let url = URL(string: "\(reLiveAPIURL)/api/auth/login") else {
            throw ReLiveError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["email": email, "password": password]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ReLiveError.loginFailed
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let token = json?["token"] as? String ?? 
                            json?["jwt"] as? String ?? 
                            (json?["data"] as? [String: Any])?["token"] as? String ?? 
                            (json?["data"] as? [String: Any])?["jwt"] as? String else {
            throw ReLiveError.noToken
        }
        saveToken(token)
        self.token = token
        self.isLoggedIn = true
    }

    func logout() {
        // Tisch-Zugang des Handys gleich mit verwerfen (sonst bleibt er im Schlüsselbund hängen)
        ReLiveDevice.shared.remove()
        deleteToken()
        token = nil
        selectedTable = nil
        isLoggedIn = false
    }

    // MARK: - Keychain
    private func saveToken(_ token: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey,
            kSecValueData as String: data
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }

    /// Das Token auch ohne Instanz lesen - der Replay-Upload laeuft unabhaengig von der Oberflaeche.
    static func storedToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "reelive_auth_token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum ReLiveError: LocalizedError {
    case invalidURL, loginFailed, noToken, networkError

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Ungültige Server-URL"
        case .loginFailed: return "Login fehlgeschlagen. Bitte prüfe deine Zugangsdaten."
        case .noToken: return "Kein Token vom Server erhalten"
        case .networkError: return "Netzwerkfehler. Bitte prüfe deine Verbindung."
        }
    }
}

struct ReLiveTable: Identifiable, Codable {
    let id: String
    let name: String
    let stream_config: ReLiveStreamConfig?
}

struct ReLiveStreamConfig: Codable {
    let rtmp_url: String
    let stream_key: String
    let overlay_url: String?
}
