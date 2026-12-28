import XCTest
@testable import VivaNative

final class DiscoveryTests: XCTestCase {
    private func client() -> ForumAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return ForumAPI(session: URLSession(configuration: config))
    }

    func testCombinedSearchSeparatesTitleAndMatchingReply() async throws {
        let request = ForumSearch(term: "swift")
        let doc = try await client().search(request, offset: 0, token: nil)
        let hits = request.results(in: doc)
        XCTAssertEqual(hits.map(\.kind), [.title, .content])
        XCTAssertEqual(hits.last?.number, 42)
        XCTAssertEqual(hits.last?.postID, "42")
        XCTAssertEqual(hits.last?.destination, .topic("1", number: 42, post: "42"))
        XCTAssertEqual(hits.first?.destination, .topic("1"))
        XCTAssertTrue(hits.last?.excerpt.contains("Swift") == true)
        let titles = ForumSearch(term: "swift", scope: .title).results(in: doc)
        XCTAssertEqual(titles.count, 1)
        XCTAssertEqual(titles.first?.kind, .title)
    }

    func testContentSearchPreservesMultipleFloorsAndUsesPostOrder() async throws {
        let request = ForumSearch(term: "Swift", scope: .content, sort: .newest)
        let doc = try await client().search(request, offset: 0, token: nil)
        XCTAssertEqual(request.results(in: doc).compactMap(\.number), [42, 3])
        XCTAssertEqual(request.parameters(offset: 20).first { $0.name == "sort" }?.value, "-createdAt")
        XCTAssertNil(ForumSearch(term: "Swift").parameters(offset: 0).first { $0.name == "sort" })
        let board = ForumSearch(term: "Swift", scope: .content, sort: .top, tag: "community")
        XCTAssertEqual(board.parameters(offset: 20).first { $0.name == "filter[tag]" }?.value, "community")
        XCTAssertEqual(board.parameters(offset: 20).first { $0.name == "sort" }?.value, "-commentCount")
    }

    func testNearFloorAndPaginationGuards() async throws {
        let doc = try await client().posts(discussionID: "1", near: 42, token: nil)
        XCTAssertEqual(doc.previousOffset, 0)
        XCTAssertTrue(doc.data.contains { $0.count("number") == 42 })
        let stale = try JSONDecoder().decode(Document.self, from: Data(#"{"data":[{"type":"posts","id":"1"}],"links":{"next":"https://example.org/?page%5Boffset%5D=20"}}"#.utf8))
        XCTAssertNil(stale.followingOffset(after: 20))
        XCTAssertEqual(stale.followingOffset(after: 0), 20)
    }

    func testForumLinksStayInStackOnlyForTrustedURLs() {
        let tags = [Resource(type: "tags", id: "2", attributes: ["slug": .string("community")])]
        func page(_ path: String) -> ForumPage? {
            ForumLink.page(URL(string: "https://bbs.viva-la-vita.org" + path)!, tags: tags)
        }
        XCTAssertEqual(page("/d/7-test/23"), .topic("7", number: 23))
        XCTAssertEqual(page("/u/reader"), .username("reader"))
        XCTAssertEqual(page("/t/community"), .board(PageResource(tags[0])))
        XCTAssertEqual(page("/?q=Swift"), .query("Swift"))
        XCTAssertNil(page("/u/a%2Fb"))
        XCTAssertNil(ForumLink.page(URL(string:"https://example.org/u/reader")!, tags: tags))
    }
}
