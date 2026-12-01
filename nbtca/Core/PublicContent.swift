import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

nonisolated enum NbtcaEndpoints {
    static let rss = "https://nbtca.space/rss.xml"
    static let events = "https://ical.nbtca.space/events.ics"
    static let status = "https://status.nbtca.space/api/status"
}

/// Anonymous upstream requests and last-success snapshots, separate from all login sessions.
actor PublicContent {
    static let shared = PublicContent()
    private let transport: URLSession
    private let cache: ArticleCache
    private let coverFetch: @Sendable (String) async throws -> String?
    init(transport: URLSession? = nil, cache: ArticleCache = .shared, coverFetch: @escaping @Sendable (String) async throws -> String? = { try await ArticlePage.fetch($0) }) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12; config.timeoutIntervalForResource = 20
        self.transport = transport ?? URLSession(configuration: config)
        self.cache = cache; self.coverFetch = coverFetch
    }
    func text(_ address: String, accept: String) async throws -> String {
        var request = URLRequest(url: URL(string: address)!)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.url?.scheme == "https", response.url?.host == request.url?.host,
              data.count <= 8 * 1024 * 1024,
              let text = String(data: data, encoding: .utf8) else {
            throw APIError(message: "服务器返回的数据格式不正确", status: (response as? HTTPURLResponse)?.statusCode)
        }
        return text
    }
    func feed() async throws -> JSONObject {
        let xml = try await text(NbtcaEndpoints.rss, accept: "application/rss+xml,application/xml,text/xml")
        var feed = try PublicRSS.parse(xml)
        var articles = (feed["featured"] as? [JSONObject] ?? []) + (feed["recent"] as? [JSONObject] ?? [])
        let deadline = Date().addingTimeInterval(8)
        // Bound cover enrichment to two requests at a time on modest devices.
        for offset in stride(from: 0, to: articles.count, by: 2) {
            guard Date() < deadline else { break }
            let end = min(offset + 2, articles.count)
            let pairs = articles[offset..<end].map { ($0.string("id"), $0.string("article_url")) }
            let covers = await withTaskGroup(of: (String, String).self) { group in
                for (id, url) in pairs {
                    group.addTask { [self] in
                        let key = "upstream-cover|" + url
                        if let data = await cache.read(key), let value = try? JSONDecoder().decode(Cover.self, from: data),
                           Date().timeIntervalSince(value.savedAt) < 30 * 86400 { return (id, value.source) }
                        do {
                            guard let html = try await coverFetch(url) else { return (id, "") }
                            let cover = PublicHTML.cover(html, base: url)
                            if let data = try? JSONEncoder().encode(Cover(source: cover, savedAt: Date())) {
                                await cache.write(data, key: key)
                            }
                            return (id, cover)
                        } catch { return (id, "") }
                    }
                }
                var result: [String: String] = [:]
                for await (id, cover) in group { result[id] = cover }
                return result
            }
            try Task.checkCancellation()
            for index in offset..<end { articles[index]["cover_url"] = covers[articles[index].string("id")] ?? "" }
        }
        feed["featured"] = Array(articles.prefix(2)); feed["recent"] = Array(articles.dropFirst(2))
        return feed
    }
    private struct Cover: Codable { let source: String; let savedAt: Date }
    private struct Snapshot: Codable { let payload: Data; let savedAt: Date }
    private func snapshot(_ address: String, accept: String, ttl: TimeInterval, force: Bool) async throws -> (String, Bool) {
        let key = "upstream|" + address
        let data = await cache.read(key)
        let saved = data.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        if !force, let saved, Date().timeIntervalSince(saved.savedAt) < ttl,
           let text = String(data: saved.payload, encoding: .utf8) { return (text, false) }
        do {
            let result = try await text(address, accept: accept)
            // Validate before replacing a successful snapshot with a bad response.
            if address == NbtcaEndpoints.events { _ = try PublicICS.parse(result) }
            if address == NbtcaEndpoints.status { _ = try Self.parseStatus(result) }
            if let data = try? JSONEncoder().encode(Snapshot(payload: Data(result.utf8), savedAt: Date())) { await cache.write(data, key: key) }
            return (result, false)
        } catch is CancellationError { throw CancellationError() }
        catch {
            if let saved, let text = String(data: saved.payload, encoding: .utf8) { return (text, true) }
            throw error
        }
    }
    func calendar(force: Bool = false, now: Date = Date()) async throws -> JSONObject {
        let (text, stale) = try await snapshot(NbtcaEndpoints.events, accept: "text/calendar", ttl: 1800, force: force)
        let events = try PublicICS.parse(text).filter {
            guard let start = AppDate.parse($0.string("start")) else { return false }
            return start >= AcademicParser.calendar.startOfDay(for: now) && start <= now.addingTimeInterval(180 * 86400)
        }
        return ["name": "NBTCA 计算机协会日历", "events": events, "is_offline": stale]
    }
    func status(force: Bool = false) async throws -> JSONObject {
        let (text, stale) = try await snapshot(NbtcaEndpoints.status, accept: "application/json", ttl: 30, force: force)
        var json = try Self.parseStatus(text)
        json["is_offline"] = stale
        return json
    }
    private static func parseStatus(_ text: String) throws -> JSONObject {
        guard let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSONObject,
              json["state"] is String, json["groups"] is [JSONObject] else {
            throw APIError(message: "服务器返回的数据格式不正确")
        }
        return json
    }
}

nonisolated enum PublicHTML {
    static func text(_ html: String) -> String {
        AcademicParser.decodeHTML(AcademicParser.replacing("<[^>]*>", in: html))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func cover(_ html: String, base: String) -> String {
        for tag in AcademicParser.matches(#"(?is)<meta\s+([^>]+)>"#, html) {
            var fields: [String: String] = [:]
            for pair in AcademicParser.matches(#"([\w:-]+)\s*=\s*["']([^"']*)["']"#, tag[1]) {
                fields[pair[1].lowercased()] = AcademicParser.decodeHTML(pair[2])
            }
            if ["og:image", "twitter:image"].contains(fields["property"] ?? fields["name"] ?? ""), let value = fields["content"] {
                if value.hasPrefix("data:image/") { return value }
                if let url = URL(string: value, relativeTo: URL(string: base))?.absoluteURL, url.scheme == "https" { return url.absoluteString }
            }
        }
        return ""
    }
}

nonisolated enum PublicRSS {
    static func parse(_ text: String) throws -> JSONObject {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw APIError(message: "资讯数据格式不正确")
        }
        let delegate = FeedDelegate()
        let parser = XMLParser(data: Data(text.utf8)); parser.shouldResolveExternalEntities = false; parser.delegate = delegate
        guard parser.parse(), delegate.channel else { throw APIError(message: "资讯数据格式不正确") }
        let rows = delegate.items.compactMap { fields -> (Date?, JSONObject)? in
            let value = fields["link"]?.first ?? fields["guid"]?.first ?? ""
            guard let url = ArticlePage.sourceURL(URL(string: value, relativeTo: URL(string: "https://nbtca.space"))?.absoluteString ?? "") else { return nil }
            let id = String(url.path.dropFirst("/posts/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty else { return nil }
            let dateString = fields["pubDate"]?.first ?? ""
            let date = date(dateString)
            let tags = (fields["category"] ?? []).map { PublicHTML.text($0) }.filter { !$0.isEmpty }
            let author = PublicHTML.text(fields["author"]?.first ?? fields["dc:creator"]?.first ?? "NBTCA")
            return (date, ["id": id, "title": PublicHTML.text(fields["title"]?.first ?? ""), "category": tags.first ?? "资讯",
                "published": date.map { AppDate.display($0, format: "yyyy 年 M 月 d 日") } ?? dateString,
                "author": author, "summary": PublicHTML.text(fields["description"]?.first ?? ""), "tags": tags, "article_url": url.absoluteString])
        }.sorted { ($0.0 ?? .distantPast) > ($1.0 ?? .distantPast) }
        var seen = Set<String>()
        let articles = rows.map(\.1).filter { seen.insert($0.string("id")).inserted }.prefix(14)
        return ["featured": Array(articles.prefix(2)), "recent": Array(articles.dropFirst(2))]
    }
    static func date(_ text: String) -> Date? {
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai"); formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
    private final class FeedDelegate: NSObject, XMLParserDelegate {
        var channel = false, items: [[String: [String]]] = []
        private var depth = 0, itemDepth: Int?, key = "", value = "", item: [String: [String]] = [:]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
            depth += 1
            if name == "channel" { channel = true }
            if name == "item" { itemDepth = depth; item = [:] }
            else if let itemDepth, depth == itemDepth + 1 { key = name; value = "" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if itemDepth != nil { value += string } }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { if itemDepth != nil { value += String(decoding: data, as: UTF8.self) } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            if let itemDepth, depth == itemDepth + 1 { item[key, default: []].append(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if name == "item" { items.append(item); itemDepth = nil }
            depth -= 1
        }
    }
}

nonisolated enum PublicICS {
    static func parse(_ text: String) throws -> [JSONObject] {
        guard text.contains("BEGIN:VCALENDAR"), text.contains("END:VCALENDAR") else { throw APIError(message: "日历数据格式不正确") }
        var lines: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !lines.isEmpty { lines[lines.count - 1] += line.dropFirst() }
            else { lines.append(line) }
        }
        var current: [String: (String, String)]?, events: [JSONObject] = []
        let iso = ISO8601DateFormatter()
        for line in lines {
            if line == "BEGIN:VEVENT" { current = [:]; continue }
            if line == "END:VEVENT", let fields = current {
                current = nil
                guard let raw = fields["DTSTART"], let start = date(raw.1, parameters: raw.0),
                      let title = fields["SUMMARY"]?.1, !title.isEmpty, fields["STATUS"]?.1 != "CANCELLED" else { continue }
                let allDay = raw.0.contains("VALUE=DATE") || raw.1.count == 8
                let end = fields["DTEND"].flatMap { date($0.1, parameters: $0.0) } ??
                    (allDay ? AcademicParser.calendar.date(byAdding: .day, value: 1, to: start)! : start.addingTimeInterval(3600))
                let description = fields["DESCRIPTION"]?.1 ?? ""
                let explicitURL = fields["URL"]?.1 ?? ""
                let link = explicitURL.isEmpty ? AcademicParser.matches(#"https?://[^\s，。；）]+"#, description).first?.first ?? "" : explicitURL
                let id = fields["UID"]?.1 ?? title + "|" + raw.1
                events.append(["id": id, "title": title, "description": description, "location": fields["LOCATION"]?.1 ?? "",
                    "start": iso.string(from: start), "end": iso.string(from: end), "all_day": allDay, "url": link])
                continue
            }
            guard current != nil, let split = line.firstIndex(of: ":") else { continue }
            let head = String(line[..<split]), name = String(head.split(separator: ";").first ?? "").uppercased()
            current?[name] = (head, unescape(String(line[line.index(after: split)...])))
        }
        return events.sorted { $0.string("start") < $1.string("start") }
    }
    static func unescape(_ text: String) -> String {
        var result = "", escaped = false
        for char in text {
            if escaped { result.append(char == "n" || char == "N" ? "\n" : char); escaped = false }
            else if char == "\\" { escaped = true }
            else { result.append(char) }
        }
        if escaped { result.append("\\") }; return result
    }
    static func date(_ value: String, parameters: String) -> Date? {
        let zone = AcademicParser.matches(#"TZID="?([^;"\s]+)"?"#, parameters).first.flatMap { TimeZone(identifier: $0[1]) } ?? TimeZone(identifier: "Asia/Shanghai")!
        for format in ["yyyyMMdd", "yyyyMMdd'T'HHmmss'Z'", "yyyyMMdd'T'HHmmssZ", "yyyyMMdd'T'HHmmss", "yyyyMMdd'T'HHmm"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.isLenient = false
            formatter.timeZone = value.hasSuffix("Z") ? TimeZone(secondsFromGMT: 0) : zone; formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return AppDate.parse(value)
    }
}
