import XCTest
@testable import VivaNative

final class ForumSiteTests: XCTestCase {
    func testMirrorRoutingPreservesQueryAndTrustedOrigins() throws {
        let api = ForumAPI()
        let r = try api.request(path: "posts", query: [.init(name: "filter[q]", value: "图 & A")], token: "fixture")
        XCTAssertEqual(r.url?.host, "bbs2.viva-la-vita.org")
        let main = ForumSite.main.resolve(r)
        XCTAssertEqual(main.url?.host, "bbs.viva-la-vita.org")
        XCTAssertEqual(main.value(forHTTPHeaderField: "Authorization"), "Token fixture")
        XCTAssertEqual(ForumSite.mirror.resolve(main).url, r.url)
        XCTAssertFalse(ForumSite.sameOrigin(main.url, r.url))
        for bad in ["https://bbs2.viva-la-vita.org.example/", "https://bbs2.viva-la-vita.org:8443/", "https://reader@bbs2.viva-la-vita.org/", "http://bbs2.viva-la-vita.org/"] {
            let url = try XCTUnwrap(URL(string: bad))
            XCTAssertNil(ForumSite.origin(url))
            XCTAssertEqual(ForumSite.main.resolve(url), url)
        }
        let topic = try XCTUnwrap(NativeHTML.safeURL("http://bbs2.viva-la-vita.org/d/7/25"))
        XCTAssertEqual(ForumLink.page(topic, tags: []), .topic("7", number: 25))
    }

    func testOnlySiteFailuresTriggerSwitch() {
        func fails(_ code: Int, _ body: String) -> Bool {
            let response = HTTPURLResponse(url: ForumSite.mirror.api, statusCode: code, httpVersion: nil, headerFields: nil)!
            return ForumSite.unavailable(response, data: Data(body.utf8))
        }
        XCTAssertTrue(fails(502, "{}"))
        XCTAssertTrue(fails(403, "<html>"))
        XCTAssertTrue(fails(200, "  <!DOCTYPE html>"))
        for code in [200, 401, 403, 404, 422, 429] { XCTAssertFalse(fails(code, "{}")) }
        XCTAssertFalse(ForumSite.connectionFailed(URLError(.cancelled)))
        XCTAssertFalse(ForumSite.connectionFailed(CancellationError()))
    }

    @MainActor func testReadRetriesOnceOnMainAndRestoresMirror() async throws {
        let net = ForumNetwork.shared
        let old = net.current
        let manager = NodeManager(testScores: [0: 100])
        defer { manager.clear(); net.install(old) }
        await manager.importNodes("vless://123e4567-e89b-42d3-a456-426614174000@127.0.0.1:9999?security=none#Local")
        let first = net.current
        var attempts = [ForumSite]()
        let value = try await net.withReadRoute(manager: manager) { route -> Int in
            attempts.append(route.site)
            if route.tunnel == nil { throw URLError(.timedOut) }
            return 42
        }
        XCTAssertEqual(value, 42)
        XCTAssertEqual(attempts, [.mirror, .main])
        XCTAssertTrue(manager.usingMain)
        let fallback = try manager.fallback(after: first)
        XCTAssertTrue(fallback === net.current)
        XCTAssertEqual(fallback.api.configuration.proxyConfigurations.count, 1)
        manager.mirrorOnline = false
        await manager.retryMirror()
        XCTAssertTrue(net.current === fallback)
        manager.mirrorOnline = true
        await manager.retryMirror()
        XCTAssertFalse(manager.usingMain)
        XCTAssertEqual(net.current.site, .mirror)
        XCTAssertNil(net.current.tunnel)
        XCTAssertTrue(manager.profile.enabled)
    }

    @MainActor func testWritesPreflightAndNeverReplay() async throws {
        let net = ForumNetwork.shared
        let old = net.current
        let manager = NodeManager(testScores: [0: 100])
        defer { manager.clear(); net.install(old) }
        await manager.importNodes("vless://123e4567-e89b-42d3-a456-426614174000@127.0.0.1:9999?security=none#Local")
        let request = try ForumAPI().request(path: "posts", method: "POST", body: ["data": "fixture"])
        var sends = 0
        do {
            _ = try await net.submit(request, manager: manager) { route, actual in
                sends += 1
                XCTAssertNil(route.tunnel)
                XCTAssertEqual(actual.url, request.url)
                throw URLError(.networkConnectionLost)
            }
            XCTFail("An interrupted post cannot be treated as delivered")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        XCTAssertEqual(sends, 1)
        XCTAssertTrue(manager.usingMain)
        await manager.retryMirror()
        manager.mirrorOnline = false
        _ = try await net.submit(request, manager: manager) { route, actual in
            sends += 1
            XCTAssertNotNil(route.tunnel)
            XCTAssertEqual(actual.url?.host, ForumSite.main.rawValue)
            XCTAssertEqual(actual.httpBody, request.httpBody)
            return (Data(), HTTPURLResponse(url: actual.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertEqual(sends, 2)
        manager.setEnabled(false)
        XCTAssertThrowsError(try manager.fallback(after: net.current))
        XCTAssertNil(net.current.tunnel)
    }

    func testCookiesStayOnSelectedHostAndReadingCacheIsShared() async throws {
        let cookies = try [ForumSite.main, .mirror].map { site in
            try XCTUnwrap(HTTPCookie(properties: [.domain: site.rawValue, .path: "/", .name: "session", .value: site == .mirror ? "direct" : "proxy", .secure: "TRUE"]))
        }
        for site in [ForumSite.main, .mirror] {
            let request = try AttachmentSession.request(uuid: "123e4567-e89b-12d3-a456-426614174000", postID: "1", csrf: "fixture", cookies: cookies, site: site)
            XCTAssertEqual(request.url?.host, site.rawValue)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), site == .mirror ? "session=direct" : "session=proxy")
        }
        let cache = ReadingCache()
        let a = await cache.key(ForumSite.main.api, token: nil, kind: .document)
        let b = await cache.key(ForumSite.mirror.api, token: nil, kind: .document)
        XCTAssertEqual(a.name, b.name)
    }
}
