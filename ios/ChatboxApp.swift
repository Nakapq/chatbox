import ChatboxCore
import Observation
import Security
import SwiftUI

@main
struct ChatboxApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView(state: state)
                .tint(Self.tint)
        }
    }

    private static var tint: Color {
        #if SWIFT_PACKAGE
        .accentColor
        #else
        Color("AccentColor")
        #endif
    }
}

@MainActor
@Observable
final class AppState {
    private static let fallbackURL = URL(string: "http://localhost:8080")!
    private static let serverAddressKey = "chatbox-server-address"
    private var api: APIClient
    private var service: any ChatService
    private(set) var session: ChatSession?
    private(set) var restoring = true
    private(set) var isDemo = false

    var serverAddress: String { api.baseURL.absoluteString }

    init() {
        let savedAddress = UserDefaults.standard.string(forKey: Self.serverAddressKey)
        let configuredAddress = Bundle.main.object(forInfoDictionaryKey: "ChatboxAPIBaseURL") as? String
        let client = APIClient(baseURL: Self.serverURL(savedAddress ?? configuredAddress ?? "") ?? Self.fallbackURL)
        api = client
        service = client
    }

    func configureServer(_ input: String) throws {
        guard session == nil else {
            throw ChatError(status: 0, message: "Sign out before changing the server address.")
        }
        guard let url = Self.serverURL(input) else {
            throw ChatError(status: 0, message: "Enter a server address with http:// or https://, such as http://192.168.1.20:8080.")
        }
        guard url != api.baseURL else { return }
        let status = SavedSession.remove()
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ChatError(status: 0, message: "Could not clear the saved session before changing servers.")
        }
        let client = APIClient(baseURL: url)
        api = client
        service = client
        UserDefaults.standard.set(url.absoluteString, forKey: Self.serverAddressKey)
    }

    private static func serverURL(_ input: String) -> URL? {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.port.map((1...65535).contains) ?? true,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.path == "/" { parts.path = "" }
        return parts.url
    }

    func restore() async {
        guard restoring else { return }
        defer { restoring = false }
        guard let token = SavedSession.read() else { return }
        do {
            let user = try await api.account(token: token)
            session = ChatSession(user: user, token: token)
        } catch let error as ChatError where error.status == 401 {
            SavedSession.remove()
        } catch {
            // The saved sign-in can be restored the next time the app launches online.
        }
    }

    func signIn(username: String, password: String, registering: Bool) async throws {
        let newSession = try await api.signIn(username: username, password: password, registering: registering)
        try SavedSession.save(newSession.token)
        service = api
        isDemo = false
        session = newSession
    }

    func startDemo() {
        service = DemoService()
        isDemo = true
        session = ChatSession(user: DemoService.currentUser, token: "demo")
    }

    func signOut() async throws {
        guard let session else { return }
        if !isDemo {
            do {
                try await api.signOut(token: session.token)
            } catch let error as ChatError where error.status == 401 {}
            SavedSession.remove()
        }
        self.session = nil
        service = api
        isDemo = false
    }

    func request<Value: Sendable>(_ action: (any ChatService, String) async throws -> Value) async throws -> Value {
        guard let activeSession = session else { throw ChatError(status: 401, message: "Sign in to continue.") }
        do {
            return try await action(service, activeSession.token)
        } catch let error as ChatError where error.status == 401 && !isDemo && session?.token == activeSession.token {
            SavedSession.remove()
            session = nil
            throw error
        }
    }
}

private enum SavedSession {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "edu.chatbox.app",
         kSecAttrAccount as String: "current-session"]
    }

    static func read() -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        let payload = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(query as CFDictionary, payload as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(payload) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw ChatError(status: 0, message: "Could not save the session in your device’s Keychain.")
        }
    }

    @discardableResult
    static func remove() -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

func chatErrorText(_ error: any Error) -> String {
    if error is URLError {
        return "Could not connect to Chatbox. Check that the backend is running and try again."
    }
    return error.localizedDescription
}
