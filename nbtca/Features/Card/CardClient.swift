import Foundation
import WebKit
import Security
import CryptoKit
import Observation

nonisolated struct CardCookieArchive: Codable {
    let savedAt: Date
    let cookies: [[String: String]]
    init(_ values: [HTTPCookie], now: Date = Date()) {
        savedAt = now
        cookies = values.filter { Self.accepts($0, now: now) }.map { cookie in
            var fields = ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path,
                "secure": cookie.isSecure ? "1" : "0", "httpOnly": cookie.isHTTPOnly ? "1" : "0"]
            if let expires = cookie.expiresDate { fields["expires"] = String(expires.timeIntervalSince1970) }
            if let sameSite = cookie.sameSitePolicy { fields["sameSite"] = sameSite.rawValue }
            return fields
        }
    }
    static func accepts(_ cookie: HTTPCookie, now: Date = Date()) -> Bool {
        cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == "card.nbtca.space" &&
            (cookie.expiresDate.map { $0 > now } ?? true)
    }
    func restored(now: Date = Date()) -> [HTTPCookie] {
        guard savedAt <= now, now.timeIntervalSince(savedAt) < 7 * 86400 else { return [] }
        return cookies.compactMap { fields in
            guard let name = fields["name"], let value = fields["value"], let domain = fields["domain"], let path = fields["path"] else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if fields["secure"] == "1" { properties[.secure] = "TRUE" }
            if fields["httpOnly"] == "1" { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let raw = fields["expires"], let timestamp = Double(raw) { properties[.expires] = Date(timeIntervalSince1970: timestamp) }
            if let raw = fields["sameSite"] { properties[.sameSitePolicy] = raw }
            guard let cookie = HTTPCookie(properties: properties), Self.accepts(cookie, now: now) else { return nil }
            return cookie
        }
    }
}

nonisolated struct CardPageCache {
    private var session: String?
    private var entries: [String: (page: CardPage, savedAt: Date)] = [:]

    mutating func bind(to session: String?) {
        if self.session != session {
            clear()
            self.session = session
        }
    }

    mutating func clear() { entries.removeAll() }

    func lookup(_ path: String, freshOnly: Bool, now: Date = Date()) -> CardPage? {
        guard let entry = entries[path] else { return nil }
        let ttl: TimeInterval = freshOnly ? (path == "/e" ? 60 : 300) : 7 * 86400
        return (0...ttl).contains(now.timeIntervalSince(entry.savedAt)) ? entry.page : nil
    }

    mutating func store(_ page: CardPage, path: String, now: Date = Date()) {
        guard session != nil, CardRoute.page(path), !path.hasPrefix("/e/"), page.cacheable else {
            entries.removeValue(forKey: path)
            return
        }
        entries[path] = (page, now)
        if entries.count > 24, let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt }) {
            entries.removeValue(forKey: oldest.key)
        }
    }
}

@MainActor @Observable
final class CardClient {
    static let shared = CardClient()
    let dataStore: WKWebsiteDataStore
    private(set) var mediaRevision = UUID()
    private(set) var loginRevision = UUID()
    private let images: ArticleCache
    private let requestData: (URLRequest) async throws -> (Data, URLResponse)
    private(set) var contentRevision = UUID()
    @ObservationIgnored private var pages = CardPageCache()
    @ObservationIgnored private var pageEpoch = UUID()
    @ObservationIgnored private var sessionEpoch = UUID()
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var logoutTask: Task<Void, Never>?
    @ObservationIgnored private var oauthGrant: CardOAuthGrant?
    @ObservationIgnored private var oauthRefresh: Task<String, Error>?
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var knownIdentity: String?
    @ObservationIgnored private var observedIdentity = false
    @ObservationIgnored private var loginRequired = false
    @ObservationIgnored private var reportedAccessDenial = false
    @ObservationIgnored private var activeReads: [String: UUID] = [:]

    private struct Session {
        let epoch: UUID
        let key: String?
    }
    private static func keychainQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "space.nbtca.ios",
         kSecAttrAccount as String: account]
    }
    convenience init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 45
        let transport = URLSession(configuration: config, delegate: CardRedirectPolicy(), delegateQueue: nil)
        self.init(dataStore: Logto.websiteDataStore,
                  mediaDirectory: URL.cachesDirectory.appendingPathComponent("CardMedia"),
                  requestData: { try await transport.data(for: $0) })
    }

    init(dataStore: WKWebsiteDataStore, mediaDirectory: URL,
         requestData: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.dataStore = dataStore
        self.images = ArticleCache(directory: mediaDirectory)
        self.requestData = requestData
    }

    func restore() async {
        guard dataStore.isPersistent else { return }
        if let restoreTask { await restoreTask.value; return }
        let epoch = sessionEpoch
        let task = Task {
            guard self.sessionEpoch == epoch else { return }
            if let data = self.storedData("card.oauth") {
                self.oauthGrant = try? JSONDecoder().decode(CardOAuthGrant.self, from: data)
            }
            if self.oauthGrant == nil { await self.restoreCookies(epoch: epoch) }
        }
        restoreTask = task
        await task.value
    }

    func waitForLogout() async {
        while let logoutTask { await logoutTask.value }
    }

    private func restoreCookies(epoch: UUID) async {
        guard let data = storedData("card.session"),
              let archive = try? JSONDecoder().decode(CardCookieArchive.self, from: data) else { return }
        let saved = archive.restored()
        let existing = await dataStore.httpCookieStore.allCookies().filter { CardCookieArchive.accepts($0) }
        let currentToken = existing.first { $0.name == "CF_Authorization" && $0.path == "/" }
        let savedToken = saved.first { $0.name == "CF_Authorization" && $0.path == "/" }
        if let currentToken, currentToken.value != savedToken?.value { return }
        for cookie in saved {
            guard epoch == sessionEpoch else { return }
            // WebKit can already hold newer credentials from the official login page.
            if !existing.contains(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }) {
                await dataStore.httpCookieStore.setCookie(cookie)
            }
        }
    }
    func didLogin() async throws {
        guard logoutTask == nil else { throw CancellationError() }
        removeOAuthGrant()
        resetSession()
        loginRevision = UUID()
        let epoch = sessionEpoch
        await images.removeAll()
        guard epoch == sessionEpoch else { throw CancellationError() }
        try await persist()
        guard epoch == sessionEpoch else { throw CancellationError() }
    }
    func acceptOAuth(_ grant: CardOAuthGrant, expectedLogin: UUID, account: UserProfile?) async throws {
        await waitForLogout()
        await restore()
        try Task.checkCancellation()
        guard expectedLogin == loginRevision, account?.sub == AuthStore.shared.user?.sub else { throw CancellationError() }
        var request = URLRequest(url: CardRoute.url("/me")!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + grant.accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await requestData(request)
        guard let response = response as? HTTPURLResponse, response.url == request.url,
              (200..<300).contains(response.statusCode), response.mimeType == "text/html", data.count < 12 * 1024 * 1024,
              let html = String(data: data, encoding: .utf8) else { throw CardError.accessDenied }
        let page = try await CardHTMLParser().parse(html, path: "/me")
        guard let email = page.accountEmail, !email.isEmpty else { throw CardError.login }
        if let account {
            guard !account.email.isEmpty else { throw CardError.message("当前 NBTCA 账号缺少可核对的邮箱，请改用 App 内授权") }
            guard email.caseInsensitiveCompare(account.email) == .orderedSame else {
                throw CardError.message("Card 授权使用了另一个账号，请选择当前 NBTCA 账号")
            }
        }
        try Task.checkCancellation()
        guard expectedLogin == loginRevision, account?.sub == AuthStore.shared.user?.sub else { throw CancellationError() }
        try save(grant, account: "card.oauth")
        oauthRefresh?.cancel()
        oauthRefresh = nil
        oauthGrant = grant
        resetSession()
        if dataStore.isPersistent { SecItemDelete(Self.keychainQuery("card.session") as CFDictionary) }
        loginRevision = UUID()
        await images.removeAll()
    }

    private func persist() async throws {
        guard dataStore.isPersistent, oauthGrant == nil else { return }
        let epoch = sessionEpoch
        let archive = CardCookieArchive(await dataStore.httpCookieStore.allCookies())
        guard sessionEpoch == epoch else { throw CancellationError() }
        try save(archive, account: "card.session")
    }

    private func storedData(_ account: String) -> Data? {
        var query = Self.keychainQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count < 512 * 1024 else { return nil }
        return data
    }

    private func save<T: Encodable>(_ value: T, account: String) throws {
        guard dataStore.isPersistent else { return }
        let data = try JSONEncoder().encode(value)
        let query = Self.keychainQuery(account)
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var query = query; values.forEach { query[$0.key] = $0.value }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw CardError.message("无法保存登录凭证") }
        } else if status != errSecSuccess { throw CardError.message("无法保存登录凭证") }
    }
    private func removeOAuthGrant() {
        oauthRefresh?.cancel()
        oauthRefresh = nil
        oauthGrant = nil
        if dataStore.isPersistent { SecItemDelete(Self.keychainQuery("card.oauth") as CFDictionary) }
    }

    func logout(preservingLogto: Bool = false) async {
        let previousLogout = logoutTask
        if let previousLogout, preservingLogto { await previousLogout.value; return }
        resetSession()
        removeOAuthGrant()
        if dataStore.isPersistent { SecItemDelete(Self.keychainQuery("card.session") as CFDictionary) }
        let epoch = sessionEpoch
        let task = Task {
            await previousLogout?.value
            await self.restoreTask?.value
            if preservingLogto {
                let cookies = self.dataStore.httpCookieStore
                for cookie in await cookies.allCookies() {
                    let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    if domain == "card.nbtca.space" || cookie.name == "CF_Authorization" {
                        await cookies.deleteCookie(cookie)
                    }
                }
            } else {
                await self.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            }
            await self.images.removeAll()
            if epoch == self.sessionEpoch { self.logoutTask = nil }
        }
        logoutTask = task
        loginRevision = UUID()
        await task.value
    }

    func clearPageCache() {
        pageEpoch = UUID()
        activeReads.removeAll()
        pages.clear()
    }

    private func resetSession() {
        sessionEpoch = UUID()
        mediaRevision = UUID()
        writing = false
        observedIdentity = false
        loginRequired = false
        reportedAccessDenial = false
        pages.bind(to: nil)
        clearPageCache()
    }

    private func credentials(for url: URL) async -> (key: String?, header: String) {
        if let oauthGrant { return (oauthGrant.cacheKey, "") }
        let cookies = await dataStore.httpCookieStore.allCookies().filter { CardCookieArchive.accepts($0) }
        let tokens = Set(cookies.filter { $0.name == "CF_Authorization" && $0.path == "/" && !$0.value.isEmpty }.map(\.value))
        let key = tokens.count == 1 ? tokens.first.map { token in
            SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        } : nil
        let values = cookies.filter {
            url.path == $0.path || url.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/")
        }.sorted { $0.path.count > $1.path.count }
        return (key, HTTPCookie.requestHeaderFields(with: values)["Cookie"] ?? "")
    }

    private func session(expectedLogin: UUID? = nil) async throws -> Session {
        await waitForLogout()
        let epoch = sessionEpoch
        await restore()
        let key = await credentials(for: CardRoute.url("/me")!).key
        try Task.checkCancellation()
        guard epoch == sessionEpoch else { throw CancellationError() }
        if observedIdentity && knownIdentity != key {
            resetSession()
            loginRevision = UUID()
            await images.removeAll()
            // Re-read credentials after yielding so another login cannot reuse this scope.
            return try await session(expectedLogin: expectedLogin)
        }
        observedIdentity = true
        knownIdentity = key
        pages.bind(to: loginRequired ? nil : key)
        guard expectedLogin == nil || expectedLogin == loginRevision else { throw CancellationError() }
        return Session(epoch: epoch, key: key)
    }

    private func check(_ session: Session) async throws {
        let actual = await credentials(for: CardRoute.url("/me")!).key
        try Task.checkCancellation()
        guard session.epoch == sessionEpoch, actual == session.key else { throw CancellationError() }
    }

    private func reject(_ error: CardError, session: Session) async throws -> Never {
        try await invalidateAccess(error, session: session)
        throw error
    }

    private func invalidateAccess(_ error: CardError, session: Session) async throws {
        guard session.epoch == sessionEpoch else { throw CancellationError() }
        clearPageCache()
        // Avoid repeatedly restarting image tasks when several protected URLs return 403.
        if !reportedAccessDenial {
            reportedAccessDenial = true
            mediaRevision = UUID()
        }
        if case .login = error, !loginRequired {
            loginRequired = true
            sessionEpoch = UUID()
            writing = false
            pages.bind(to: nil)
            if dataStore.isPersistent {
                SecItemDelete(Self.keychainQuery("card.session") as CFDictionary)
                SecItemDelete(Self.keychainQuery("card.oauth") as CFDictionary)
            }
            oauthRefresh?.cancel()
            oauthRefresh = nil
            loginRevision = UUID()
        }
        await images.removeAll()
    }

    private func send(_ url: URL, session: Session, method: String = "GET", body: Data? = nil, contentType: String? = nil) async throws -> (Data, HTTPURLResponse) {
        guard url.scheme == "https", url.host == "card.nbtca.space", url.port == nil,
              url.user == nil, url.password == nil else { throw CardError.message("Card 返回了无效跳转") }
        let bearer = CardRoute.publicEventPage(url.path) ? nil : try await oauthToken(session: session)
        let credentials = await credentials(for: url)
        try Task.checkCancellation()
        guard sessionEpoch == session.epoch, session.key == credentials.key else { throw CancellationError() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method; request.httpBody = body
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        else if !credentials.header.isEmpty { request.setValue(credentials.header, forHTTPHeaderField: "Cookie") }
        request.setValue("text/html,application/json,image/*", forHTTPHeaderField: "Accept")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if method != "GET" {
            request.setValue(CardRoute.origin, forHTTPHeaderField: "Origin")
            request.setValue(CardRoute.origin + url.path, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await requestData(request)
        try await check(session)
        guard let response = response as? HTTPURLResponse, response.url?.host == "card.nbtca.space", data.count <= 12 * 1024 * 1024 else {
            throw CardError.message("Card 返回了无效响应")
        }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String { result[key] = String(describing: pair.value) }
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) where cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == "card.nbtca.space" {
            guard sessionEpoch == session.epoch else { throw CancellationError() }
            if cookie.expiresDate.map({ $0 <= Date() }) == true { await dataStore.httpCookieStore.deleteCookie(cookie) }
            else { await dataStore.httpCookieStore.setCookie(cookie) }
        }
        guard sessionEpoch == session.epoch else { throw CancellationError() }
        return (data, response)
    }

    private func oauthToken(session: Session) async throws -> String? {
        guard let grant = oauthGrant, grant.cacheKey == session.key, !loginRequired else { return nil }
        if grant.expires.timeIntervalSinceNow > 30 { return grant.accessToken }
        if let oauthRefresh { return try await oauthRefresh.value }
        let task = Task { @MainActor in
            let updated = try await CardOAuth.refresh(grant)
            try Task.checkCancellation()
            guard session.epoch == self.sessionEpoch, self.oauthGrant?.id == grant.id else { throw CancellationError() }
            try self.save(updated, account: "card.oauth")
            self.oauthGrant = updated
            return updated.accessToken
        }
        oauthRefresh = task
        defer { if session.epoch == sessionEpoch { oauthRefresh = nil } }
        do { return try await task.value }
        catch CardError.login { try await reject(.login, session: session) }
    }

    func page(_ path: String, force: Bool = false) async throws -> CardPage {
        try await load(path, force: force).page
    }

    func load(_ path: String, force: Bool = false) async throws -> (page: CardPage, usingCachedCopy: Bool) {
        let epoch = pageEpoch
        let session = try await session()
        guard epoch == pageEpoch else { throw CancellationError() }
        if !force, let page = pages.lookup(path, freshOnly: true) { return (page, false) }
        let readID = UUID()
        activeReads[path] = readID
        defer { if activeReads[path] == readID { activeReads.removeValue(forKey: path) } }
        do {
            let page = try await fetch(path, session: session)
            guard epoch == pageEpoch else { throw CancellationError() }
            let publicOAuthPage = oauthGrant != nil && CardRoute.publicEventPage(path)
            if page.signedOut && session.key != nil && !loginRequired && !publicOAuthPage {
                // Public pages can report a revoked login in an otherwise successful 200 response.
                try await invalidateAccess(.login, session: session)
            } else if activeReads[path] == readID && !writing {
                pages.store(page, path: path)
            }
            return (page, false)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut].contains(error.code) {
            try await check(session)
            guard epoch == pageEpoch, let cached = pages.lookup(path, freshOnly: false) else { throw error }
            return (cached, true)
        }
    }

    nonisolated static func allowsPageRedirect(_ url: URL, path: String, method: String, status: Int) -> Bool {
        guard url.scheme == "https", url.host == "card.nbtca.space", url.port == nil, url.user == nil,
              url.password == nil, url.fragment == nil, url.path == path, CardRoute.page(path) else { return false }
        if url.query == nil { return true }
        return method == "POST" && path.hasPrefix("/e/") && status == 303 && url.query == "issued"
    }

    private func fetch(_ path: String, fields: [String: String]? = nil, session: Session) async throws -> CardPage {
        guard CardRoute.page(path), var url = CardRoute.url(path) else { throw CardError.message("Card 返回了无效跳转") }
        var method = fields == nil ? "GET" : "POST"
        var parts = URLComponents(); parts.queryItems = fields?.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var body = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        for _ in 0..<6 {
            let (data, response) = try await send(url, session: session, method: method, body: body, contentType: method == "GET" ? nil : "application/x-www-form-urlencoded")
            if [301,302,303,307,308].contains(response.statusCode) {
                guard let location = response.value(forHTTPHeaderField: "Location"), let next = URL(string: location, relativeTo: url)?.absoluteURL,
                      next.scheme == "https", next.host == "card.nbtca.space" else { try await reject(.login, session: session) }
                if next.path == "/forbidden" { try await reject(.accessDenied, session: session) }
                guard Self.allowsPageRedirect(next, path: path, method: method, status: response.statusCode) else {
                    try await reject(.login, session: session)
                }
                url = next
                if [301,302,303].contains(response.statusCode) { method = "GET"; body = nil }
                continue
            }
            if response.statusCode == 401 { try await reject(.login, session: session) }
            if response.statusCode == 403 { try await reject(.accessDenied, session: session) }
            guard (200..<300).contains(response.statusCode), response.mimeType == "text/html", let html = String(data: data, encoding: .utf8) else {
                throw CardError.message("Card 请求失败（\(response.statusCode)）")
            }
            let page: CardPage
            do { page = try await CardHTMLParser().parse(html, path: path) }
            catch CardError.login { try await reject(.login, session: session) }
            try await check(session)
            if page.signedOut && fields != nil { try await reject(.login, session: session) }
            if !page.signedOut && session.key != nil && !loginRequired { try await persist(); try await check(session) }
            return page
        }
        throw CardError.message("Card 跳转次数过多，请重新登录")
    }
    nonisolated static func confirmClaim(_ page: CardPage) throws {
        if !page.claimError.isEmpty { throw CardError.message(page.claimError) }
        guard page.claimConfirmed else {
            throw CardError.message(page.notice.isEmpty ? "活动券尚未领取成功，请检查信息或名额后重试" : page.notice)
        }
    }

    nonisolated static func confirmProfile(_ page: CardPage) throws {
        guard !page.cards.isEmpty, page.profileSaved else { throw CardError.message("服务端未确认保存，请刷新查看") }
    }

    private func beginWrite(_ session: Session) async throws {
        guard session.epoch == sessionEpoch else { throw CancellationError() }
        guard session.key != nil && !loginRequired else { try await reject(.login, session: session) }
        guard !writing else { throw CardError.message("另一项 Card 操作正在进行，请稍后重试") }
        writing = true
        clearPageCache()
    }

    private func finishWrite(_ session: Session) {
        guard session.epoch == sessionEpoch else { return }
        writing = false
        clearPageCache()
        contentRevision = UUID()
    }

    func claim(_ path: String, fields: [String: String], expectedLogin: UUID? = nil) async throws -> CardPage {
        guard path.hasPrefix("/e/"), CardRoute.page(path) else { throw CardError.message("活动地址无效") }
        let session = try await session(expectedLogin: expectedLogin)
        try await beginWrite(session)
        defer { finishWrite(session) }
        let result = try await fetch(path, fields: fields, session: session)
        try Self.confirmClaim(result)
        return result
    }

    func saveProfile(fields: [String: String], expectedLogin: UUID? = nil) async throws -> CardPage {
        let session = try await session(expectedLogin: expectedLogin)
        try await beginWrite(session)
        defer { finishWrite(session) }
        let result = try await fetch("/me", fields: fields, session: session)
        try Self.confirmProfile(result)
        return result
    }

    func image(_ path: String) async throws -> Data? {
        guard let url = CardRoute.media(path) else { return nil }
        let session = try await session()
        guard let scope = session.key, !loginRequired else { return nil }
        let revision = mediaRevision
        let key = scope + "|" + path
        if let data = await images.read(key) {
            try await check(session)
            return revision == mediaRevision ? data : nil
        }
        let (data, response) = try await send(url, session: session)
        if response.statusCode == 401 || (300..<400).contains(response.statusCode) { try await reject(.login, session: session) }
        if response.statusCode == 403 { try await reject(.accessDenied, session: session) }
        guard (200..<300).contains(response.statusCode), response.mimeType?.hasPrefix("image/") == true,
              mediaRevision == revision else { return nil }
        try await check(session)
        guard mediaRevision == revision else { return nil }
        await images.write(data, key: key)
        return mediaRevision == revision ? data : nil
    }

    func upload(kind: String, full: Data, thumbnail: Data, expectedLogin: UUID? = nil) async throws {
        guard ["background", "portrait"].contains(kind), full.count + thumbnail.count <= 4 * 1024 * 1024 else { throw CardError.message("图片处理后仍超过 4MB，请选择较小图片") }
        let session = try await session(expectedLogin: expectedLogin)
        try await beginWrite(session)
        defer { finishWrite(session) }
        let boundary = "Card-" + UUID().uuidString
        var body = Data()
        for (name, data) in [("full",full), ("thumb",thumbnail)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(name).png\"\r\nContent-Type: image/png\r\n\r\n".utf8)); body.append(data); body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        let (data, response) = try await send(CardRoute.url("/api/me/media?kind=" + kind)!, session: session, method: "PUT", body: body, contentType: "multipart/form-data; boundary=" + boundary)
        if (300..<400).contains(response.statusCode) || response.statusCode == 401 { try await reject(.login, session: session) }
        if response.statusCode == 403 { try await reject(.accessDenied, session: session) }
        guard (200..<300).contains(response.statusCode), response.mimeType == "application/json",
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = json["key"] as? String, key.hasPrefix("members/"),
              let media = CardRoute.media("/media/" + key), media.lastPathComponent.hasPrefix(kind + "-") else { throw CardError.message("图片保存失败（\(response.statusCode)）") }
        try await check(session)
        mediaRevision = UUID(); await images.removeAll()
        try await check(session)
        try await persist()
        try await check(session)
    }
}

final class CardRedirectPolicy: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                               newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class CardHTMLParser: NSObject, WKNavigationDelegate {
    private var browser: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?
    func parse(_ html: String, path: String) async throws -> CardPage {
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        let browser = WKWebView(frame: .zero, configuration: configuration); self.browser = browser
        browser.navigationDelegate = self
        defer { browser.stopLoading(); browser.navigationDelegate = nil; self.browser = nil }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }; self?.finish(.failure(CardError.message("Card 返回了验证页面，请重新登录")))
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            browser.loadHTMLString("<html><head><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\"></head><body></body></html>", baseURL: nil)
        }
        try Task.checkCancellation()
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "card-parser", withExtension: "js", subdirectory: "Card") ?? bundle.url(forResource: "card-parser", withExtension: "js") else {
            throw CardError.message("Card 返回了无效响应")
        }
        let script = try String(contentsOf: url, encoding: .utf8)
        let parse = """
        try { return (
        \(script)
        ); } catch (error) { return error.message === 'CARD_LOGIN_REQUIRED' ? 'LOGIN' : 'UNSUPPORTED'; }
        """
        let result = try await browser.callAsyncJavaScript(parse, arguments: ["html": html, "path": path], in: nil, contentWorld: .defaultClient)
        guard let value = result as? String else { throw CardError.message("Card 返回了无效响应") }
        if value == "LOGIN" { throw CardError.login }
        if value == "UNSUPPORTED" { throw CardError.message("Card 页面结构已变化，请更新 App 后重试") }
        return try JSONDecoder().decode(CardPage.self, from: Data(value.utf8))
    }
    private func finish(_ result: Result<Void, Error>) { let pending = continuation; continuation = nil; pending?.resume(with: result) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(CardError.message("Card 返回了无效响应"))) }
}
