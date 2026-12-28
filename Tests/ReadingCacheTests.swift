import XCTest
@testable import VivaNative

private final class CountingProtocol: URLProtocol {
    static let lock = NSLock()
    static var count = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let index = Self.lock.withLock { Self.count += 1; return Self.count }
        let body = Data("{\"data\":[{\"type\":\"discussions\",\"id\":\"\(index)\",\"attributes\":{}}]}".utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ReadingCacheTests: XCTestCase {
    func api(cache: ReadingCache? = nil) -> ForumAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingProtocol.self]
        return ForumAPI(session: URLSession(configuration: config), cache: cache)
    }
    func testReopeningTopicReusesResultAndSeparatesAccounts() async throws {
        let api = api()
        let first = try await api.document("discussions/55", token: "first")
        let second = try await api.document("discussions/55", token: "first")
        XCTAssertEqual(first.data.first?.id, second.data.first?.id)
        let other = try await api.document("discussions/55", token: "second")
        XCTAssertNotEqual(first.data.first?.id, other.data.first?.id)
    }

    func testDiskReopenQuerySeparationAndPullToRefresh() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = api(cache: ReadingCache(directory: dir))
        let first = try await one.discussions(query: "a", token: nil)
        let two = api(cache: ReadingCache(directory: dir))
        let reopened = try await two.discussions(query: "a", token: nil)
        XCTAssertEqual(first.data.first?.id, reopened.data.first?.id)
        let different = try await two.discussions(query: "b", token: nil)
        XCTAssertNotEqual(first.data.first?.id, different.data.first?.id)
        let fresh = try await ReadingCache.$forceNetwork.withValue(true) {
            try await two.discussions(query: "a", token: nil)
        }
        XCTAssertNotEqual(first.data.first?.id, fresh.data.first?.id)
        let last = try await two.discussions(query: "a", token: nil)
        XCTAssertEqual(last.data.first?.id, fresh.data.first?.id)
    }

    func testCacheLifetimeNoStoreAndLateResponses() async throws {
        let cache = ReadingCache()
        let url = URL(string: "https://example.org/item")!
        let key = await cache.key(url, token: nil, kind: .document)
        let image = await cache.key(url, token: nil, kind: .image)
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let denied = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Cache-Control": "no-store"])!
        let bytes = Data("sample".utf8)
        await cache.save(bytes, for: key, response: ok)
        await cache.save(bytes, for: image, response: ok)
        let future = Date().addingTimeInterval(301)
        let expired = await cache.read(key, now: future)
        let kept = await cache.read(image, now: future)
        XCTAssertNil(expired)
        XCTAssertEqual(kept, bytes)
        await cache.save(bytes, for: image, response: denied)
        let rejected = await cache.read(image)
        XCTAssertNil(rejected)
        await cache.clear()
        await cache.save(bytes, for: key, response: ok)
        let newKey = await cache.key(url, token: nil, kind: .document)
        let late = await cache.read(newKey)
        XCTAssertNil(late)
    }

    func testWritingInvalidatesButReadProgressKeepsCache() async throws {
        let api = api()
        let first = try await api.document("discussions/12", token: "user")
        _ = try await api.update(type: "discussions", id: "12", attributes: ["lastReadPostNumber": 2], token: "user")
        let same = try await api.document("discussions/12", token: "user")
        XCTAssertEqual(first.data.first?.id, same.data.first?.id)
        _ = try await api.update(type: "discussions", id: "12", attributes: ["title": "Updated"], token: "user")
        let changed = try await api.document("discussions/12", token: "user")
        XCTAssertNotEqual(first.data.first?.id, changed.data.first?.id)
    }
}
