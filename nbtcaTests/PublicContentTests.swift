import XCTest
@testable import nbtca

@MainActor
final class PublicContentTests: XCTestCase {
    func testRSSUsesSourceMetadataCategoriesAndNestedArticlePaths() throws {
        let xml = """
        <rss><channel><item><title>旧文章</title><link>https://nbtca.space/posts/old/</link><pubDate>2024-01-01</pubDate></item>
        <item><title><![CDATA[Go &amp; Swift]]></title><link>https://nbtca.space/posts/blogs/Tech/test/</link><pubDate>Wed, 16 Sep 2026 00:00:00 GMT</pubDate><author>作者</author>
        <category>技术</category><category>开发</category><description><![CDATA[<p>真实<strong>摘要</strong> &amp; 内容</p>]]></description></item>
        <item><link>https://evil.test/posts/invalid</link></item><item><link>javascript:alert(1)</link></item></channel></rss>
        """
        let feed = NewsFeed(try PublicRSS.parse(xml))
        XCTAssertEqual(feed.all.map(\.id), ["blogs/Tech/test", "old"])
        XCTAssertEqual(feed.all.first?.title,"Go & Swift")
        XCTAssertEqual(feed.all.first?.author,"作者")
        XCTAssertEqual(feed.all.first?.tags,["技术","开发"])
        XCTAssertEqual(feed.all.first?.summary,"真实摘要 & 内容")
        XCTAssertEqual(feed.all.first?.published,"2026 年 9 月 16 日")
        XCTAssertEqual(feed.all.last?.author,"NBTCA")
    }
    func testRSSRejectsHTMLMalformedXMLAndExternalEntities() {
        for invalid in ["<html><body>login</body></html>","<rss><channel>","<!DOCTYPE rss [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><rss><channel>&x;</channel></rss>"] {
            XCTAssertThrowsError(try PublicRSS.parse(invalid))
        }
    }
    func testRSSKeepsOlderArticlesAndDeduplicatesIDs() throws {
        let items = (1...30).map { index in
            let category = index == 1 ? "<category>归档</category>" : ""
            return "<item><link>/posts/\(index)/</link><title>\(index)</title><pubDate>2026-09-\(String(format: "%02d", index))</pubDate>\(category)</item>"
        }.joined()
        let feed = NewsFeed(try PublicRSS.parse("<rss><channel>" + items + "<item><link>/posts/1/</link></item></channel></rss>"))
        XCTAssertEqual(feed.featured.map(\.id), ["30", "29"])
        XCTAssertEqual(feed.recent.count, 28)
        XCTAssertEqual(feed.all.map(\.id), (1...30).reversed().map(String.init))
        XCTAssertTrue(feed.categories.contains("归档"))
    }
    func testCoverExtractionSupportsRelativeAndInlineImagesAndRejectsUnsafeSchemes() {
        XCTAssertEqual(PublicHTML.cover("<meta content='../cover.png?x=1&amp;y=2' property='og:image'>",base:"https://nbtca.space/posts/a/"),"https://nbtca.space/posts/cover.png?x=1&y=2")
        XCTAssertEqual(PublicHTML.cover("<meta name='twitter:image' content='data:image/png;base64,AAAA'>",base:"https://nbtca.space"),"data:image/png;base64,AAAA")
        XCTAssertEqual(PublicHTML.cover("<meta property='og:image' content='javascript:alert(1)'>",base:"https://nbtca.space"),"")
    }
    func testBlogArchiveAssociatesCoversWithArticleIDs() throws {
        let html = """
        <a href='/posts/blogs/Tech/older/'><img class="small archive-cover" src='/images/older.webp?x=1&amp;y=2'></a>
        <a href='https://nbtca.space/posts/inline'><img src="data:image/png;base64,AAAA" class='archive-cover'></a>
        <a href='/posts/unsafe'><img class='archive-cover' src='javascript:alert(1)'></a>
        <a href='https://example.test/posts/foreign'><img class='archive-cover' src='/images/other.webp'></a>
        <a href='/posts/icon'><img class='avatar' src='/images/icon.webp'></a>
        """
        XCTAssertEqual(PublicHTML.blogCovers(html), [
            "blogs/Tech/older": "https://nbtca.space/images/older.webp?x=1&y=2",
            "inline": "data:image/png;base64,AAAA"
        ])
    }
    func testICSUnfoldsEscapesLocationsAndHonorsTimeZonesAndAllDayEnd() throws {
        let text = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:one
        DTSTART;TZID=Asia/Shanghai:20261104T090000
        DTEND;TZID=Asia/Shanghai:20261104T100000
        SUMMARY:协会
         活动
        DESCRIPTION:第一行\\n第二行\\,内容\\;说明\\\\结束
        LOCATION:教室A
        END:VEVENT
        BEGIN:VEVENT
        UID:all-day
        DTSTART;VALUE=DATE:20261105
        SUMMARY:全天活动
        END:VEVENT
        BEGIN:VEVENT
        UID:utc
        DTSTART:20261106T010000Z
        SUMMARY:UTC
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;TZID=America/New_York:20261107T090000
        SUMMARY:其他时区
        END:VEVENT
        END:VCALENDAR
        """
        let events = try PublicICS.parse(text)
        XCTAssertEqual(events.count,4)
        let first = AssociationEvent(events[0])
        XCTAssertEqual(first.title,"协会活动"); XCTAssertEqual(first.location,"教室A")
        XCTAssertEqual(first.description,"第一行\n第二行,内容;说明\\结束")
        XCTAssertTrue(first.timeLabel.contains("09:00")); XCTAssertTrue(first.timeLabel.contains("10:00"))
        let allDay = AssociationEvent(events[1])
        XCTAssertTrue(allDay.allDay); XCTAssertEqual(allDay.end!.timeIntervalSince(allDay.start!),86400)
        XCTAssertTrue(AssociationEvent(events[2]).timeLabel.contains("09:00"))
        XCTAssertTrue(AssociationEvent(events[3]).timeLabel.contains("22:00"))
    }
    func testICSSkipsCancelledInvalidDatesAndDoesNotExecuteHTML() throws {
        XCTAssertThrowsError(try PublicICS.parse("<html>login</html>"))
        let events = try PublicICS.parse("BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:取消\nDTSTART:20261104T090000\nSTATUS:CANCELLED\nEND:VEVENT\nBEGIN:VEVENT\nSUMMARY:错误\nDTSTART:20261340\nEND:VEVENT\nEND:VCALENDAR")
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(PublicICS.unescape(#"a\\nb\nc"#),"a\\nb\nc")
    }
    func testStatusDirectSourceCacheRefreshAndOfflineFallback() async throws {
        let (repo,folder) = repository(); defer { try? FileManager.default.removeItem(at:folder) }
        var calls = 0
        PublicURLProtocol.handler = { request in
            calls += 1
            XCTAssertEqual(request.url?.absoluteString,NbtcaEndpoints.status)
            XCTAssertNil(request.value(forHTTPHeaderField:"Authorization")); XCTAssertNil(request.value(forHTTPHeaderField:"Cookie"))
            return (200,"application/json",Data(#"{"state":"operational","groups":[{"name":"协会","components":[{"id":"one","state":"operational"}]}]}"#.utf8))
        }
        let status = ServiceStatus(try await repo.status())
        XCTAssertEqual(status.total,1); XCTAssertFalse(status.offline)
        _ = try await repo.status(); XCTAssertEqual(calls,1)
        PublicURLProtocol.handler = { _ in calls += 1; throw URLError(.notConnectedToInternet) }
        let stale = ServiceStatus(try await repo.status(force:true))
        XCTAssertTrue(stale.offline); XCTAssertEqual(stale.total,1); XCTAssertEqual(calls,2)
        PublicURLProtocol.handler = { _ in (200,"text/html",Data("<html>login</html>".utf8)) }
        let retained = try await repo.status(force:true)
        XCTAssertEqual(retained.string("state"),"operational")
    }
    func testCalendarRecomputesUpcomingWindowFromCachedICS() async throws {
        let (repo,folder) = repository(); defer { try? FileManager.default.removeItem(at:folder) }
        let body = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:one\nSUMMARY:活动\nDTSTART:20261104T090000\nEND:VEVENT\nEND:VCALENDAR"
        PublicURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,NbtcaEndpoints.events)
            return (200,"text/calendar",Data(body.utf8))
        }
        let before = try await repo.calendar(now:AcademicParser.dateTime("2026-11-04","08:00")!)
        XCTAssertEqual(before.objects("events").count,1)
        let after = try await repo.calendar(now:AcademicParser.dateTime("2026-11-05","08:00")!)
        XCTAssertEqual(after.objects("events").count,0)
    }
    func testFeedLoadsEveryArticleUsingOnlyRSS() async throws {
        let (repo, folder) = repository()
        defer { try? FileManager.default.removeItem(at:folder) }
        var requests: [URL?] = []
        PublicURLProtocol.handler = { request in
            requests.append(request.url)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let items = (1...16).map { "<item><title>文章</title><link>/posts/test-\($0)/</link><pubDate>2026-09-\(String(format: "%02d", $0))</pubDate></item>" }.joined()
            return (200,"application/rss+xml",Data(("<rss><channel>" + items + "</channel></rss>").utf8))
        }
        let feed = NewsFeed(try await repo.feed())
        XCTAssertEqual(feed.all.count, 16)
        XCTAssertEqual(feed.all.last?.id, "test-1")
        XCTAssertEqual(requests, [URL(string: NbtcaEndpoints.rss)])
    }
    private func repository() -> (PublicContent,URL) {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [PublicURLProtocol.self]
        return (PublicContent(transport:URLSession(configuration:config),cache:ArticleCache(directory:folder)),folder)
    }
}

final class PublicURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int,String,Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status,mime,data) = try XCTUnwrap(Self.handler)(request)
            let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:["Content-Type":mime])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
    override func stopLoading() { }
}
