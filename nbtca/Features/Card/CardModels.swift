import Foundation

nonisolated enum CardRoute {
    static let origin = "https://card.nbtca.space"
    static func url(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              let url = URL(string: origin + path), url.scheme == "https", url.host == "card.nbtca.space",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
    static func page(_ path: String) -> Bool {
        if ["/me", "/e", "/members"].contains(path) { return true }
        return path != "/e/new" && path.range(of: #"\A/(members|e)/[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil
    }
    static func publicEventPage(_ path: String) -> Bool { path == "/e" || path.hasPrefix("/e/") }
    static func media(_ path: String) -> URL? {
        guard let url = url(path), url.path.hasPrefix("/media/members/"), !url.path.contains("..") else { return nil }
        return url
    }
    static func thumbnail(_ path: String) -> String {
        guard media(path) != nil, !path.contains(".thumb."), let dot = path.lastIndex(of: "."), dot > (path.lastIndex(of: "/") ?? path.startIndex) else { return path }
        return String(path[..<dot]) + ".thumb" + String(path[dot...])
    }
}

nonisolated struct MemberCard: Codable, Identifiable, Equatable {
    var id: String { path.isEmpty ? name + "|" + alias : path }
    let name, alias, section, role, joined, github: String
    var word, motto: String
    var hue: Double
    let background, portrait, path: String
    func editing(_ fields: [String: String]) -> MemberCard {
        MemberCard(name: name, alias: alias, section: fields["section"] ?? section, role: fields["role"] ?? role,
            joined: fields["joined"] ?? joined, github: fields["github"] ?? github, word: fields["word"] ?? word,
            motto: fields["motto"] ?? motto, hue: Double(fields["hue"] ?? "") ?? hue, background: background, portrait: portrait, path: path)
    }
}

nonisolated struct CardEvent: Codable, Identifiable {
    var id: String { path }
    let path, chip, title, summary: String
    let pass: CardPass?
}

nonisolated struct CardPass: Codable, Equatable {
    let state, date, word, name, title, venue, day, time, serial, qr: String
    let checkInOpen: Bool
    var hostNote: String? = nil
    var canReveal: Bool { state == "valid" && checkInOpen && !qr.isEmpty }
}

nonisolated struct CardGuestWallet: Codable {
    let title, description: String
    let shelves: [CardShelf]
}

nonisolated struct CardShelf: Codable {
    let title, emptyText: String
    let tickets: [CardWalletTicket]
}

nonisolated struct CardWalletTicket: Codable {
    let title, note, serial, path: String
    let pass: CardPass
}

nonisolated struct CardClaimField: Codable, Identifiable, Equatable {
    var id: String { name }
    let name, label, value: String
    let required: Bool
    let maxLength: Int
    let hidden: Bool
}

nonisolated struct CardPage: Codable {
    let cards: [MemberCard]
    let fields: [String: String]
    let events: [CardEvent]
    let pass: CardPass?
    let title, chip, when, summary, holder, notice: String
    let timeline: [String]
    let claim, asksName, needsLogin: Bool
    let guestWallet: CardGuestWallet?
    let pastEvents: [CardEvent]
    let pastTitle: String
    let claimFields: [CardClaimField]
    let unsupportedClaimFields: [String]
    let claimError: String
    let claimConfirmed, profileSaved, cacheable, hasParticipantTicket, signedOut: Bool
    let swatchHues: [Int]
    let accountEmail: String?
}

nonisolated enum CardError: LocalizedError {
    case login, accessDenied, message(String)
    var errorDescription: String? {
        switch self {
        case .login: "Card 登录会话已失效，请重新授权"
        case .accessDenied: "当前 Card 账号没有访问权限，或登录需要重新验证"
        case .message(let text): text
        }
    }
}

nonisolated struct CardCropGeometry: Equatable {
    let scale, x, y, width, height: Double
    init(imageWidth: Double, imageHeight: Double, viewWidth: Double, viewHeight: Double, zoom: Double, panX: Double, panY: Double) {
        scale = max(viewWidth / imageWidth, viewHeight / imageHeight) * min(4, max(1, zoom))
        let limitX = max(0, (imageWidth * scale - viewWidth) / 2), limitY = max(0, (imageHeight * scale - viewHeight) / 2)
        x = (limitX - min(limitX, max(-limitX, panX))) / scale
        y = (limitY - min(limitY, max(-limitY, panY))) / scale
        width = viewWidth / scale; height = viewHeight / scale
    }
}
