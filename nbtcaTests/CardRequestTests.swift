import XCTest
import WebKit
@testable import nbtca

@MainActor
final class CardRequestTests: XCTestCase {
    private func client(requestData: @escaping (URLRequest) async throws -> (Data, URLResponse)) async throws -> CardClient {
        let store = WKWebsiteDataStore.nonPersistent()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "CF_Authorization", .value: "fixture-session", .domain: "card.nbtca.space", .path: "/", .secure: "TRUE"
        ]))
        await store.httpCookieStore.setCookie(cookie)
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return CardClient(dataStore: store, mediaDirectory: directory, requestData: requestData)
    }

    func testCardLogoutPreservesLogtoUntilAccountLogout() async throws {
        let client = try await client { _ in throw URLError(.unsupportedURL) }
        let store = client.dataStore.httpCookieStore
        let logtoCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "_session", .value: "fixture-logto", .domain: "auth.app.nbtca.space", .path: "/", .secure: "TRUE"
        ]))
        let accessCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "CF_Authorization", .value: "fixture-access", .domain: "test.cloudflareaccess.com", .path: "/", .secure: "TRUE"
        ]))
        await store.setCookie(logtoCookie)
        await store.setCookie(accessCookie)

        await client.logout(preservingLogto: true)
        let cookiesAfterCardLogout = await store.allCookies()
        XCTAssertEqual(cookiesAfterCardLogout.map(\.name), [logtoCookie.name])

        await client.logout()
        let cookiesAfterAccountLogout = await store.allCookies()
        XCTAssertTrue(cookiesAfterAccountLogout.isEmpty)
    }

    func testClaimFollowsReceiptAndRefreshesAccountLists() async throws {
        let nav = "<nav><a class='brand'>Card</a><a class='me'>我</a></nav>"
        let list = nav + "<main><h1>活动</h1><ul></ul></main>"
        let issued = nav + "<div class='info'><h1>测试活动</h1></div><div class='pass-card full' data-state='valid'></div>"
        var requests: [String] = []
        let client = try await client { request in
            let url = try XCTUnwrap(request.url)
            let route = try XCTUnwrap(request.httpMethod) + " " + url.path + (url.query.map { "?" + $0 } ?? "")
            requests.append(route)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=fixture-session")
            var headers = ["Content-Type": "text/html; charset=utf-8"]
            var status = 200
            let html: String
            switch route {
            case "GET /e":
                html = list
            case "POST /e/fixture":
                let data = try XCTUnwrap(request.httpBody)
                XCTAssertEqual(String(decoding: data, as: UTF8.self), "name=A%2BB&student_id=0001")
                status = 303
                headers["Location"] = "/e/fixture?issued"
                html = ""
            case "GET /e/fixture?issued":
                XCTAssertNil(request.httpBody)
                html = issued
            default:
                XCTFail("Unexpected request in Card fixture: " + route)
                throw URLError(.unsupportedURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
            return (Data(html.utf8), response)
        }

        let logtoCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "_session", .value: "fixture-logto", .domain: "auth.app.nbtca.space", .path: "/", .secure: "TRUE"
        ]))
        await client.dataStore.httpCookieStore.setCookie(logtoCookie)
        _ = try await client.page("/e")
        _ = try await client.page("/e")
        let page = try await client.claim("/e/fixture", fields: ["name": "A+B", "student_id": "0001"])
        XCTAssertTrue(page.claimConfirmed)
        _ = try await client.page("/e")
        XCTAssertEqual(requests, ["GET /e", "POST /e/fixture", "GET /e/fixture?issued", "GET /e"])
    }

    func testPublicSignedOutResponseDiscardsMemberSnapshot() async throws {
        var memberRequests = 0
        let client = try await client { request in
            let url = try XCTUnwrap(request.url)
            let html: String
            switch url.path {
            case "/members":
                memberRequests += 1
                if memberRequests > 1 { throw URLError(.notConnectedToInternet) }
                html = "<nav><a class='brand'>Card</a></nav><main><h1>社员墙</h1><ul></ul></main>"
            case "/e":
                html = "<nav><a class='brand'>Card</a><a class='me signin'>登录</a></nav><main><h1>活动</h1><ul></ul></main>"
            default:
                XCTFail("Unexpected request in Card fixture")
                throw URLError(.unsupportedURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                         headerFields: ["Content-Type": "text/html"]))
            return (Data(html.utf8), response)
        }

        _ = try await client.page("/members")
        _ = try await client.page("/members")
        XCTAssertEqual(memberRequests, 1)
        let guest = try await client.page("/e", force: true)
        XCTAssertTrue(guest.signedOut)
        do {
            _ = try await client.page("/members")
            XCTFail("Revoked member snapshot was returned")
        } catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
        XCTAssertEqual(memberRequests, 2)
    }
}
