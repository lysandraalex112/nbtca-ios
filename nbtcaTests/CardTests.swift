import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import nbtca

final class CardTests: XCTestCase {
    @MainActor
    func testCardDOMParserRunsInIsolatedWebKitAndMapsToNativeModel() async throws {
        let html = """
        <nav><a class="brand">Card</a></nav>
        <div class="card full" style="--hue: 212"><span class="name">测试社员</span><span class="word">TEST</span>
        <span class="sub">开发部 · 社员</span><span class="topline">Since 2024</span></div>
        <form method="post" class="form"><input name="joined" value="2024"></form>
        """
        let page = try await CardHTMLParser().parse(html,path:"/me")
        XCTAssertEqual(page.cards.first?.name,"测试社员")
        XCTAssertEqual(page.cards.first?.section,"开发部")
        XCTAssertEqual(page.fields["joined"],"2024")
        XCTAssertFalse(page.claim); XCTAssertNil(page.pass)
    }
    func testRoutesKeepCredentialsAndNavigationAtCardOrigin() {
        for path in ["/me","/e","/members","/members/test","/e/test"] { XCTAssertTrue(CardRoute.page(path)) }
        for path in ["https://evil.test","//evil.test/me","/me?next=evil","/login","/cdn-cgi/access/login","/members/../login"] { XCTAssertFalse(CardRoute.page(path),path) }
        XCTAssertNil(CardRoute.media("https://evil.test/media/members/a.png"))
        XCTAssertNil(CardRoute.media("/media/members/../../../me"))
        XCTAssertEqual(CardRoute.media("/media/members/a.png")?.host,"card.nbtca.space")
        XCTAssertEqual(CardRoute.thumbnail("/media/members/a.png"),"/media/members/a.thumb.png")
        XCTAssertEqual(CardRoute.thumbnail("/media/members/a.thumb.png"),"/media/members/a.thumb.png")
    }
    func testCardOAuthOnlyAcceptsItsOwnMatchingCallback() throws {
        let callback = "space.nbtca.ios://card-callback"
        let accepted = try XCTUnwrap(URL(string: callback + "?state=fixture&code=received"))
        XCTAssertEqual(try CardOAuth.authorizationCode(in: accepted, state: "fixture"), "received")
        let rejected = [
            "space.nbtca.ios://callback?state=fixture&code=received",
            callback + "?state=wrong&code=received",
            callback + "?state=fixture&state=fixture&code=received",
            callback + "?state=fixture&code=one&code=two",
            callback + "?state=fixture&error=access_denied&code=received"
        ]
        for url in rejected {
            XCTAssertThrowsError(try CardOAuth.authorizationCode(in: XCTUnwrap(URL(string: url)), state: "fixture"))
        }
    }
    func testCookiesStayIsolatedKeepExpiryAndRestoreSessionCookies() throws {
        let now = Date(timeIntervalSince1970:1800000000)
        func cookie(_ domain:String,expires:Date? = nil) -> HTTPCookie {
            var properties:[HTTPCookiePropertyKey:Any] = [.name:"session",.value:"synthetic-test",.domain:domain,.path:"/me",.secure:"TRUE",HTTPCookiePropertyKey("HttpOnly"):"TRUE"]
            if let expires { properties[.expires] = expires }; return HTTPCookie(properties:properties)!
        }
        let expires = now.addingTimeInterval(3600)
        let saved = CardCookieArchive([cookie("card.nbtca.space",expires:expires),cookie("jwxt.nbt.edu.cn"),cookie(".nbtca.space")],now:now)
        let roundTrip = try JSONDecoder().decode(CardCookieArchive.self,from:JSONEncoder().encode(saved))
        let restored = roundTrip.restored(now:now.addingTimeInterval(1))
        XCTAssertEqual(restored.count,1); XCTAssertEqual(restored.first?.path,"/me")
        XCTAssertTrue(restored.first!.isHTTPOnly); XCTAssertTrue(restored.first!.isSecure)
        XCTAssertEqual(restored.first?.expiresDate,expires)
        XCTAssertTrue(roundTrip.restored(now:expires).isEmpty)
        XCTAssertTrue(roundTrip.restored(now:now.addingTimeInterval(8*86400)).isEmpty)
        XCTAssertEqual(CardCookieArchive([cookie("card.nbtca.space")],now:now).restored(now:now).count,1)
    }
    func testCropRemainsInsideSourceAtMaximumPanAndZoom() {
        for image in [(1000.0,2000.0),(2000,1000),(5,7)] {
            for zoom in [0.0,1,2,4,99] {
                for pan in [-100000.0,0,100000] {
                    let g = CardCropGeometry(imageWidth:image.0,imageHeight:image.1,viewWidth:300,viewHeight:420,zoom:zoom,panX:pan,panY:pan)
                    XCTAssertGreaterThanOrEqual(g.x,0); XCTAssertGreaterThanOrEqual(g.y,0)
                    XCTAssertLessThanOrEqual(g.x + g.width,image.0 + 0.0001)
                    XCTAssertLessThanOrEqual(g.y + g.height,image.1 + 0.0001)
                    XCTAssertEqual(g.width/g.height,5.0/7.0,accuracy:0.00001)
                }
            }
        }
    }
    func testMediaProcessingKeepsTransparencyAndProducesFullAndThumbnailPNG() throws {
        let context = try XCTUnwrap(CGContext(data:nil,width:2000,height:2800,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:1,green:0,blue:0,alpha:0.5)); context.fill(CGRect(x:0,y:0,width:1000,height:2800))
        let image = try XCTUnwrap(context.makeImage()), raw = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(raw,UTType.png.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let prepared = try CardMediaProcessor.prepare(raw as Data)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(prepared as CFData,nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(decoded.height,2048); XCTAssertNotEqual(decoded.alphaInfo,.none)
        let g = CardCropGeometry(imageWidth:Double(decoded.width),imageHeight:Double(decoded.height),viewWidth:300,viewHeight:420,zoom:1.5,panX:5,panY:5)
        let cropped = try CardMediaProcessor.crop(prepared,geometry:g)
        let (full,thumb) = try CardMediaProcessor.upload(cropped)
        func dimensions(_ data:Data) throws -> (Int,Int) {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil)), image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            return (image.width,image.height)
        }
        let size = try dimensions(full), small = try dimensions(thumb)
        XCTAssertEqual(Double(size.0)/Double(size.1),5.0/7.0,accuracy:0.005)
        XCTAssertLessThanOrEqual(max(small.0,small.1),400)
        let rotated = try CardMediaProcessor.rotate(prepared), rotatedSize = try dimensions(rotated)
        XCTAssertEqual(rotatedSize.0,decoded.height); XCTAssertEqual(rotatedSize.1,decoded.width)
        XCTAssertThrowsError(try CardMediaProcessor.prepare(Data("invalid".utf8)))
    }
    func testPassDoesNotRevealClosedRedeemedOrExpiredCode() {
        func pass(_ state:String,_ open:Bool,_ qr:String = "svg") -> CardPass {
            CardPass(state:state,date:"",word:"",name:"",title:"",venue:"",day:"",time:"",serial:"",qr:qr,checkInOpen:open)
        }
        XCTAssertTrue(pass("valid",true).canReveal)
        for state in ["preview","redeemed","expired","host","issued","unknown"] { XCTAssertFalse(pass(state,true).canReveal) }
        XCTAssertFalse(pass("valid",false).canReveal); XCTAssertFalse(pass("valid",true,"").canReveal)
    }

    @MainActor
    func testVisitorWalletDecodesIntoNativeSectionsAndTickets() async throws {
        let html = """
        <nav><a class="brand">Card</a><a class="me" href="/me">访客</a></nav>
        <header class="wrap guest"><h1>我的票夹</h1><p class="lede">活动券和入场记录</p></header>
        <section class="wrap passes">
          <section class="shelf"><header><h2>待入场</h2></header><ul>
            <li><a class="pass-card thumb" data-state="valid" href="/e/example"></a>
            <p><b>测试活动</b><span>待入场</span><small>№ 1</small></p></li>
          </ul></section>
          <section class="shelf"><header><h2>票夹</h2></header><p class="muted">还没有票根。</p><ul></ul></section>
        </section>
        """
        let page = try await CardHTMLParser().parse(html, path: "/me")
        let wallet = try XCTUnwrap(page.guestWallet)
        XCTAssertTrue(page.cards.isEmpty)
        XCTAssertEqual(wallet.shelves.map(\.title), ["待入场", "票夹"])
        let ticket = try XCTUnwrap(wallet.shelves.first?.tickets.first)
        XCTAssertEqual(ticket.path, "/e/example")
        XCTAssertFalse(ticket.pass.canReveal)
        XCTAssertEqual(wallet.shelves.last?.emptyText, "还没有票根。")
    }

    @MainActor
    func testCardReceiptsMatchIssuedTicketsAndSavedMemberProfiles() async throws {
        let nav = "<nav><a class='brand'>Card</a></nav>"
        func ticket(state: String, body: String = "") async throws -> CardPage {
            try await CardHTMLParser().parse(nav + "<div class='info'><h1>测试活动</h1></div><div class='pass-card full' data-state='\(state)'></div>" + body, path: "/e/test")
        }
        let rejected = try await ticket(state: "preview", body: "<div class='act'><form class='claim'><p class='error'>请填写班级</p><input name='class_name' required></form></div>")
        XCTAssertEqual(rejected.claimFields.first?.name, "class_name")
        XCTAssertThrowsError(try CardClient.confirmClaim(rejected)) {
            XCTAssertEqual($0.localizedDescription, "请填写班级")
        }
        for state in ["valid", "redeemed", "expired"] {
            let issued = try await ticket(state: state, body: "<div class='act'><div class='issued'></div></div>")
            XCTAssertNoThrow(try CardClient.confirmClaim(issued))
        }
        let host = try await ticket(state: "host")
        XCTAssertThrowsError(try CardClient.confirmClaim(host))
        let endedWithoutTicket = try await ticket(state: "expired")
        XCTAssertThrowsError(try CardClient.confirmClaim(endedWithoutTicket))

        let card = nav + "<div class='card full'><span class='name'>测试</span></div>"
        let member = try await CardHTMLParser().parse(card, path: "/me")
        XCTAssertThrowsError(try CardClient.confirmProfile(member))
        let receipt = try await CardHTMLParser().parse(card + "<p class='notice'>已保存。</p>", path: "/me")
        XCTAssertNoThrow(try CardClient.confirmProfile(receipt))
    }

    @MainActor
    func testPageCacheSeparatesAccountsAndExcludesLiveTickets() async throws {
        let nav = "<nav><a class='brand'>Card</a></nav>"
        let list = try await CardHTMLParser().parse(nav + "<main><h1>活动</h1><ul></ul></main>", path: "/e")
        let detail = try await CardHTMLParser().parse(nav + "<div class='info'><h1>测试</h1></div><div class='pass-card full' data-state='valid'></div>", path: "/e/test")
        var cache = CardPageCache()
        let now = Date()
        cache.bind(to: "first")
        cache.store(list, path: "/e", now: now)
        cache.store(detail, path: "/e/test", now: now)
        XCTAssertNotNil(cache.lookup("/e", freshOnly: true, now: now))
        XCTAssertNil(cache.lookup("/e", freshOnly: true, now: now.addingTimeInterval(65)))
        XCTAssertNotNil(cache.lookup("/e", freshOnly: false, now: now.addingTimeInterval(65)))
        XCTAssertNil(cache.lookup("/e/test", freshOnly: false, now: now))
        cache.bind(to: "second")
        XCTAssertNil(cache.lookup("/e", freshOnly: false, now: now))
        cache.store(list, path: "/e", now: now)
        cache.clear()
        XCTAssertNil(cache.lookup("/e", freshOnly: false, now: now))
    }

    func testClaimFollowsOnlyItsOwnIssuanceRedirect() {
        func allowed(_ candidate: String, method: String = "POST", status: Int = 303) -> Bool {
            CardClient.allowsPageRedirect(URL(string: candidate)!, path: "/e/test", method: method, status: status)
        }
        XCTAssertTrue(allowed("https://card.nbtca.space/e/test?issued"))
        XCTAssertFalse(allowed("https://card.nbtca.space/e/other?issued"))
        XCTAssertFalse(allowed("https://card.nbtca.space/e/test?issued", method: "GET"))
        XCTAssertFalse(allowed("https://card.nbtca.space/e/test?issued", status: 307))
        XCTAssertFalse(allowed("https://card.nbtca.space/e/test?issued&next=/me"))
        XCTAssertFalse(allowed("https://outside.invalid/e/test?issued"))
    }
}
