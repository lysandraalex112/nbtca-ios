import CryptoKit
import Foundation

nonisolated struct CardOAuthGrant: Codable {
    let id: UUID
    let clientID: String
    let accessToken: String
    let refreshToken: String?
    let expires: Date

    var cacheKey: String { "oauth|" + id.uuidString }
}

@MainActor
enum CardOAuth {
    nonisolated static let callbackScheme = "space.nbtca.ios"
    nonisolated static let callbackHost = "card-callback"
    private static let redirectURI = callbackScheme + "://" + callbackHost
    private static let resource = CardRoute.origin + "/me"
    private static let base = "https://nbtca.cloudflareaccess.com/cdn-cgi/access/oauth/"
    private static let clientKey = "card.oauth.clientID"
    private static let transport: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration, delegate: CardRedirectPolicy(), delegateQueue: nil)
    }()

    private struct Registration: Decodable {
        let client_id: String
        let redirect_uris: [String]
        let token_endpoint_auth_method: String
    }

    private struct Tokens: Decodable {
        let access_token: String
        let token_type: String
        let expires_in: TimeInterval
        let refresh_token: String?
    }

    private struct Failure: Decodable {
        let error: String
    }

    static func authorize(open: (URL) async throws -> URL) async throws -> CardOAuthGrant {
        let clientID = try await clientID()
        let verifier = try Logto.random()
        let state = try Logto.random()
        var url = URLComponents(string: base + "authorization")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "resource", value: resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Logto.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "scope", value: "offline_access")
        ]
        let callback = try await open(url.url!)
        let code = try authorizationCode(in: callback, state: state)
        return try await exchange(clientID: clientID, fields: [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": redirectURI
        ])
    }

    static func refresh(_ grant: CardOAuthGrant) async throws -> CardOAuthGrant {
        guard let refreshToken = grant.refreshToken else { throw CardError.login }
        return try await exchange(clientID: grant.clientID, previous: grant,
                                  fields: ["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    nonisolated static func authorizationCode(in callback: URL, state: String) throws -> String {
        guard let url = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              url.scheme == callbackScheme, url.host == callbackHost, url.percentEncodedPath.isEmpty,
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              let items = url.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw CardError.message("Card 授权回调校验失败，请重试")
        }
        if items.contains(where: { $0.name == "error" }) { throw CardError.accessDenied }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw CardError.message("Card 未返回授权码，请重试")
        }
        return code
    }

    private static func clientID() async throws -> String {
        if let clientID = UserDefaults.standard.string(forKey: clientKey), !clientID.isEmpty { return clientID }
        var url = URLComponents(string: base + "registration")!
        url.queryItems = [URLQueryItem(name: "resource", value: resource)]
        let body = try JSONSerialization.data(withJSONObject: [
            "client_name": "NBTCA iOS", "redirect_uris": [redirectURI], "response_types": ["code"],
            "grant_types": ["authorization_code", "refresh_token"], "token_endpoint_auth_method": "none",
            "resource": resource
        ])
        let data = try await post(url.url!, body: body, contentType: "application/json")
        let registration = try JSONDecoder().decode(Registration.self, from: data)
        guard !registration.client_id.isEmpty, registration.redirect_uris == [redirectURI],
              registration.token_endpoint_auth_method == "none" else {
            throw CardError.message("Card 未接受 iOS 授权配置")
        }
        UserDefaults.standard.set(registration.client_id, forKey: clientKey)
        return registration.client_id
    }

    private static func exchange(clientID: String, previous: CardOAuthGrant? = nil,
                                 fields: [String: String]) async throws -> CardOAuthGrant {
        var fields = fields
        fields["client_id"] = clientID
        fields["resource"] = resource
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        let body = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let data = try await post(URL(string: base + "token")!, body: body, contentType: "application/x-www-form-urlencoded")
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty,
              tokens.access_token.utf8.allSatisfy({ (33...126).contains($0) }),
              tokens.expires_in.isFinite, tokens.expires_in > 0 else {
            throw CardError.message("Card 返回了无效授权凭证")
        }
        return CardOAuthGrant(id: previous?.id ?? UUID(), clientID: clientID, accessToken: tokens.access_token,
                              refreshToken: tokens.refresh_token ?? previous?.refreshToken,
                              expires: Date().addingTimeInterval(tokens.expires_in))
    }

    private static func post(_ url: URL, body: Data, contentType: String) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == url, data.count < 64 * 1024 else {
            throw CardError.message("Card 授权响应无效")
        }
        if (200..<300).contains(response.statusCode) { return data }
        let error = (try? JSONDecoder().decode(Failure.self, from: data))?.error
        if error == "invalid_client" { UserDefaults.standard.removeObject(forKey: clientKey) }
        if error == "invalid_grant" || error == "invalid_client" { throw CardError.login }
        throw CardError.message("Card 授权请求失败（\(response.statusCode)）")
    }
}
