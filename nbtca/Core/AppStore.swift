import SwiftUI
import Security
import CryptoKit
import WebKit
#if os(iOS)
import LogtoClient
import AuthenticationServices
#endif

@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()
    var theme: String { didSet { UserDefaults.standard.set(theme, forKey: "settings.theme") } }
    var colorScheme: ColorScheme? { theme == "light" ? .light : theme == "dark" ? .dark : nil }
    private init() {
        theme = UserDefaults.standard.string(forKey: "settings.theme") ?? "system"
    }
}

struct StoredSession: Codable {
    var accessToken: String
    var refreshToken: String?
    var expires: Date
    var profile: UserProfile
    var usedSystemBrowser: Bool? = nil
}

enum SessionKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "space.nbtca.ios",
         kSecAttrAccount as String: "logto.session"]
    }
    static func read() throws -> StoredSession? {
        var query = query; query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw APIError(message: "无法读取安全登录存储（\(status)）") }
        return try JSONDecoder().decode(StoredSession.self, from: data)
    }
    static func save(_ session: StoredSession) throws {
        let data = try JSONEncoder().encode(session)
        let values = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; values.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw APIError(message: "无法保存登录凭证（\(added)）") }
        } else if status != errSecSuccess { throw APIError(message: "无法更新登录凭证（\(status)）") }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}

enum Logto {
    static let endpoint = "https://auth.app.nbtca.space"
    static let clientID = "a3tt7oyxeounfiqqugiah"
    static let redirectURI = "https://nbtca.space/callback"
    static let browserRedirectURI = "space.nbtca.ios://callback"
    static let browserSignInEnabled = Bundle.main.object(forInfoDictionaryKey: "NBTCAEnableSystemLogin") as? String == "YES"
    static let scopes = ["openid", "profile", "email", "offline_access", "roles", "custom_data"]
    // Keep the existing Card store so both login pages reuse Logto's browser session.
    static let websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "94308362-EBB0-45AE-B2E9-00D85EC8D0F4")!)
    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw APIError(message: "无法生成安全登录参数，请重试") }
        return base64URL(Data(bytes))
    }
    static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func authorizeURL(verifier: String, state: String) -> URL {
        var parts = URLComponents(string: endpoint + "/oidc/auth")!
        parts.queryItems = ["client_id": clientID, "redirect_uri": redirectURI, "response_type": "code",
                            "scope": scopes.joined(separator: " "),
                            "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
                            "code_challenge_method": "S256", "state": state].map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts.url!
    }
    static func token(_ fields: [String: String]) async throws -> JSONObject {
        var fields = fields; fields["client_id"] = clientID
        var body = URLComponents(); body.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: endpoint + "/oidc/token")!)
        request.httpMethod = "POST"; request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return try await APIClient.send(request) as? JSONObject ?? [:]
    }
}

@MainActor @Observable
final class AuthStore {
    static let shared = AuthStore()
    private(set) var session: StoredSession?
    private(set) var busy = false
    var viewRole = "auto"
    var notice: String?
    private var revision = 0
    private var refreshTask: Task<String, Error>?
    var user: UserProfile? { session?.profile }
    var isLoggedIn: Bool { session != nil }
    var role: String {
        guard let user else { return "client" }
        if viewRole == "client" { return "client" }
        if viewRole == "member", user.isStaff { return "member" }
        return user.isAdmin ? "admin" : user.isStaff ? "member" : "client"
    }
    var isStaff: Bool { isLoggedIn && role != "client" }
    var isAdmin: Bool { isLoggedIn && role == "admin" }
    var roleName: String { role == "admin" ? "维修管理员" : role == "member" ? "维修技术员" : "报修用户" }
    private init() {
        do { session = try SessionKeychain.read() }
        catch { notice = error.localizedDescription }
    }
    func restore() async {
        guard session != nil else { return }
        let currentRevision = revision
        do {
            let token = try await validToken()
            let profile = try await fetchProfile(token)
            guard currentRevision == revision, var updated = session else { return }
            updated.profile = profile; try SessionKeychain.save(updated); session = updated
        } catch let error as APIError where error.status == 401 || error.status == 403 {
            if currentRevision == revision { clearSession(); notice = "登录已过期，请重新登录" }
        } catch { /* 网络不可用时保留已存储身份，下次请求仍校验凭证。 */ }
    }
    private func fetchProfile(_ token: String) async throws -> UserProfile {
        var infoRequest = URLRequest(url: URL(string: Logto.endpoint + "/oidc/me")!)
        infoRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let info = try await APIClient.send(infoRequest) as? JSONObject ?? [:]
        var memberRequest = URLRequest(url: URL(string: APIClient.saturday + "/member")!)
        memberRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let member = (try? await APIClient.send(memberRequest)) as? JSONObject ?? [:]
        return try UserProfile(info: info, member: member)
    }
    func login(code: String, verifier: String) async throws {
        guard !busy else { throw APIError(message: "已有登录正在进行") }
        revision += 1; let currentRevision = revision
        busy = true; defer { if currentRevision == revision { busy = false } }
        let tokens = try await Logto.token(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": Logto.redirectURI])
        try await finishLogin(token: tokens.string("access_token"), refreshToken: tokens["refresh_token"] as? String,
                              expires: Date().addingTimeInterval(tokens["expires_in"] as? Double ?? 3600),
                              preservingLogto: true, revision: currentRevision)
    }
    #if os(iOS)
    func loginInBrowser() async throws {
        guard Logto.browserSignInEnabled else { throw APIError(message: "尚未启用系统浏览器登录") }
        guard !busy else { throw APIError(message: "已有登录正在进行") }
        revision += 1; let currentRevision = revision
        busy = true; defer { if currentRevision == revision { busy = false } }
        let config = try LogtoConfig(endpoint: Logto.endpoint, appId: Logto.clientID, scopes: Logto.scopes,
                                     usingPersistStorage: false)
        let client = LogtoClient(useConfig: config)
        do {
            try await client.signInWithBrowser(redirectUri: Logto.browserRedirectURI)
        } catch let error as LogtoClientErrors.SignIn
            where (error.innerError as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
            throw CancellationError()
        }
        let token = try await client.getAccessToken(for: nil)
        guard let refreshToken = client.refreshToken, !refreshToken.isEmpty else {
            throw APIError(message: "登录服务未返回续期凭证")
        }
        // The SDK exposes the access token without its expiry. Refresh on the first API use.
        try await finishLogin(token: token, refreshToken: refreshToken, expires: Date(),
                              preservingLogto: false, revision: currentRevision)
    }
    #endif
    private func finishLogin(token: String, refreshToken: String?, expires: Date,
                             preservingLogto: Bool, revision currentRevision: Int) async throws {
        try Task.checkCancellation()
        guard currentRevision == revision else { throw CancellationError() }
        guard !token.isEmpty else { throw APIError(message: "登录服务未返回访问凭证") }
        let profile = try await fetchProfile(token)
        try Task.checkCancellation()
        guard currentRevision == revision else { throw CancellationError() }
        // Access may still have a session from an account used before this sign-in.
        await CardClient.shared.logout(preservingLogto: preservingLogto)
        try Task.checkCancellation()
        guard currentRevision == revision else { throw CancellationError() }
        let newSession = StoredSession(accessToken: token, refreshToken: refreshToken, expires: expires,
                                       profile: profile, usedSystemBrowser: !preservingLogto)
        try SessionKeychain.save(newSession); session = newSession; viewRole = "auto"; notice = nil
    }
    func validToken() async throws -> String {
        guard let session else { throw APIError(message: "请先登录 NBTCA 账号", status: 401) }
        if session.expires.timeIntervalSinceNow > 60 { return session.accessToken }
        if let refreshTask { return try await refreshTask.value }
        guard let refresh = session.refreshToken else { clearSession(); throw APIError(message: "登录已过期，请重新登录", status: 401) }
        let currentRevision = revision
        let task = Task<String, Error> { @MainActor in
            do {
                let tokens = try await Logto.token(["grant_type": "refresh_token", "refresh_token": refresh])
                guard currentRevision == self.revision else { throw CancellationError() }
                let token = tokens.string("access_token")
                guard !token.isEmpty else { throw APIError(message: "刷新登录凭证失败") }
                let updated = StoredSession(accessToken: token, refreshToken: tokens["refresh_token"] as? String ?? refresh,
                                            expires: Date().addingTimeInterval(tokens["expires_in"] as? Double ?? 3600),
                                            profile: session.profile, usedSystemBrowser: session.usedSystemBrowser)
                try SessionKeychain.save(updated); self.session = updated
                return token
            } catch let error as APIError where error.status == 400 || error.status == 401 {
                if currentRevision == self.revision { self.clearSession() }
                throw error
            }
        }
        refreshTask = task
        defer { if currentRevision == revision { refreshTask = nil } }
        return try await task.value
    }
    func logout() async {
        clearSession()
        await CardClient.shared.logout()
    }
    private func clearSession() {
        revision += 1; refreshTask?.cancel(); refreshTask = nil
        session = nil; viewRole = "auto"; busy = false; SessionKeychain.clear()
        do { try FormDraftStore.shared.clear() }
        catch { notice = "维修草稿未能清除：" + error.localizedDescription }
    }
}
