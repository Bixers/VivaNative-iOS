import XCTest
@testable import VivaNative

final class ReferenceParityTests: XCTestCase {
    func api() -> ForumAPI { let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]; return ForumAPI(session: URLSession(configuration: config)) }
    func document(_ value: [String: Any]) throws -> Document { try JSONDecoder().decode(Document.self, from: JSONSerialization.data(withJSONObject: value)) }
    func testRecommendedUsesServerDefaultAndSubscriptionFilter() async throws {
        _ = try await api().discussions(sort: "front", token: "fixture", subscription: "follow")
        let request = try XCTUnwrap(FixtureProtocol.lastRequest)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertFalse(query.contains { $0.name == "sort" })
        XCTAssertEqual(query.first { $0.name == "filter[subscription]" }?.value, "follow")
    }
    func testBoardFilterDoesNotMixWithSearchOperators() async throws {
        _ = try await api().discussions(query: "标题", tag: "community", token: nil)
        let request = try XCTUnwrap(FixtureProtocol.lastRequest)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "filter[q]" }?.value, "标题")
        XCTAssertEqual(query.first { $0.name == "filter[tag]" }?.value, "community")
    }
    func testPollDraftValidationAndCreationPayload() async throws {
        var draft = PollDraft(); draft.question = "投票"; draft.answers = ["浅色", "深色"]; draft.multiple = true; draft.maxVotes = 9
        let attributes = try draft.attributes(maxOptions: 10)
        XCTAssertEqual(attributes["maxVotes"] as? Int, 2)
        _ = try await api().publish(title: "投票主题", content: "正文", tags: ["1"], token: "fixture", poll: draft)
        let data = try XCTUnwrap(FixtureProtocol.lastRequest?.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let resource = try XCTUnwrap(body["data"] as? [String: Any]); let attrs = try XCTUnwrap(resource["attributes"] as? [String: Any])
        XCTAssertEqual((attrs["poll"] as? [String: Any])?["question"] as? String, "投票")
        draft.answers = ["相同", " 相同 "]; XCTAssertThrowsError(try draft.attributes(maxOptions: 10))
        draft.answers = ["一个", ""]; XCTAssertThrowsError(try draft.attributes(maxOptions: 10))
        draft.answers = ["A", "B", "C"]; XCTAssertThrowsError(try draft.attributes(maxOptions: 2))
    }
    func testPollVotePermissionsAndUnknownOption() async throws {
        let doc = try document(["data": FixtureProtocol.samplePoll, "included": FixtureProtocol.pollOptions])
        var poll = ForumPoll(try XCTUnwrap(doc.data.first), in: doc)
        XCTAssertThrowsError(try poll.validate(["unknown"]))
        XCTAssertThrowsError(try poll.validate(["71", "72"]))
        _ = try await api().vote(poll: poll, choices: ["71"], token: "fixture")
        XCTAssertEqual(FixtureProtocol.lastRequest?.httpMethod, "PATCH")
        XCTAssertEqual(FixtureProtocol.lastRequest?.url?.path, "/api/polls/7/votes")
        poll.resource.attributes["hasEnded"] = .bool(true)
        XCTAssertThrowsError(try poll.validate(["71"]))
    }
    func testAccountPasswordUsesTopLevelMetaAndChecksIdentity() async throws {
        let user = try await api().updateAccount(id: "1", attributes: ["nickname": "新昵称"], currentPassword: "current", token: "fixture")
        XCTAssertEqual(user.text("nickname"), "新昵称")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(FixtureProtocol.lastRequest?.httpBody)) as? [String: Any])
        XCTAssertEqual((body["meta"] as? [String: String])?["password"], "current")
        XCTAssertNil((body["data"] as? [String: Any])?["password"])
    }
    func testMarkdownInsertionKeepsCursorAndUnicode() {
        let text = "你好🌸世界"
        let inserted = MarkdownEdit.insert("[附件]", into: text, selection: NSRange(location: 4, length: 0))
        XCTAssertEqual(inserted.0, "你好🌸[附件]世界")
        XCTAssertEqual(inserted.1.location, 8)
        let wrapped = MarkdownEdit.wrap(text, selection: NSRange(location: 4, length: 2), before: "**", after: "**", placeholder: "粗体")
        XCTAssertEqual(wrapped.0, "你好🌸**世界**")
        XCTAssertEqual(wrapped.1, NSRange(location: 6, length: 2))
    }
    func testNotificationResolvesSpecificPostRatherThanFirstPost() throws {
        let notification: [String: Any] = ["type": "notifications", "id": "1", "relationships": ["subject": ["data": ["type": "posts", "id": "3"]]]]
        let doc = try document(["data": notification, "included": [FixtureProtocol.post("3", authenticated: true), FixtureProtocol.topic("1", authenticated: true)]])
        let target = try XCTUnwrap(NotificationTarget(notification: XCTUnwrap(doc.data.first), included: doc.included))
        XCTAssertEqual(target.discussionID, "1"); XCTAssertEqual(target.number, 3); XCTAssertEqual(target.postID, "3")
    }
    func testPaginationExtractsOnlyOffsetNeverFollowsLinkHost() throws {
        let doc = try document(["data": [], "links": ["next": "http://untrusted.example/posts?page%5Boffset%5D=40"]])
        XCTAssertEqual(doc.nextOffset, 40)
        let request = try api().request(path: "posts", query: [.init(name: "page[offset]", value: String(try XCTUnwrap(doc.nextOffset)))], token: "fixture")
        XCTAssertEqual(request.url?.host, "bbs2.viva-la-vita.org")
    }
    func testInternalDiscussionLinksValidateOriginAndTarget() {
        XCTAssertEqual(ForumLink.destination(URL(string: "https://bbs.viva-la-vita.org/d/123-title/17")!)?.number, 17)
        XCTAssertEqual(ForumLink.destination(URL(string: "https://bbs.viva-la-vita.org/d/123-title")!)?.discussion, "123")
        XCTAssertNil(ForumLink.destination(URL(string: "https://attacker.example/d/123/17")!))
        XCTAssertNil(ForumLink.destination(URL(string: "https://bbs.viva-la-vita.org:444/d/123/17")!))
        XCTAssertNil(ForumLink.destination(URL(string: "https://bbs.viva-la-vita.org/d/not-an-id")!))
    }
    @MainActor func testPollDraftIsIsolatedAcrossAccounts() {
        let name = "ReferenceParityTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = AppStore(api: api(), defaults: defaults, restoreSession: false)
        store.session = LoginSession(token: "one", userId: 1)
        var poll = PollDraft(); poll.question = "账号一"; store.savePollDraft(poll)
        store.session = LoginSession(token: "two", userId: 2); XCTAssertNil(store.pollDraft())
        store.session = LoginSession(token: "one", userId: 1); XCTAssertEqual(store.pollDraft()?.question, "账号一")
    }
    func testProtectedAttachmentRequiresPostAndCSRFAndScopesCookies() throws {
        let id = "123e4567-e89b-12d3-a456-426614174000"
        let forum = try XCTUnwrap(HTTPCookie(properties: [.domain: "bbs2.viva-la-vita.org", .path: "/", .name: "flarum_session", .value: "fixture-session", .secure: "TRUE"]))
        let unrelated = try XCTUnwrap(HTTPCookie(properties: [.domain: "other.example", .path: "/", .name: "unrelated", .value: "must-not-send"]))
        let request = try AttachmentSession.request(uuid: id, postID: "123", csrf: "csrf_test", cookies: [forum, unrelated])
        XCTAssertEqual(request.url?.path, "/api/fof/download/" + id + "/123/csrf_test")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie")?.contains("fixture-session") == true)
        XCTAssertFalse(request.value(forHTTPHeaderField: "Cookie")?.contains("unrelated") == true)
        XCTAssertThrowsError(try AttachmentSession.request(uuid: id, postID: "../123", csrf: "csrf", cookies: []))
        XCTAssertThrowsError(try AttachmentSession.request(uuid: id, postID: "123", csrf: "csrf/unsafe", cookies: []))
    }
    func testAttachmentSessionAcceptsOnlyForumHTTPSAndExtractsCSRF() {
        XCTAssertEqual(AttachmentSession.csrfToken(in: #"<script>{"csrfToken":"abc_123-Z"}</script>"#), "abc_123-Z")
        XCTAssertNil(AttachmentSession.csrfToken(in: "Access denied"))
        XCTAssertFalse(AttachmentSession.isForumOrigin(URL(string: "https://bbs.viva-la-vita.org:444/")))
        XCTAssertFalse(AttachmentSession.isForumOrigin(URL(string: "http://bbs.viva-la-vita.org/")))
        XCTAssertFalse(AttachmentSession.isForumOrigin(URL(string: "https://example.org/")))
    }
    func testAttachmentVerificationDoesNotRejectJSONOrHTMLFiles() throws {
        let url = URL(string: "https://bbs.viva-la-vita.org/api/fof/download/example")!
        let verification = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"]))
        XCTAssertTrue(AttachmentSession.isVerificationResponse(verification))
        for mime in ["application/json", "text/html"] {
            let file = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": mime, "Content-Disposition": "attachment; filename=example.txt"]))
            XCTAssertFalse(AttachmentSession.isVerificationResponse(file))
        }
    }

}
