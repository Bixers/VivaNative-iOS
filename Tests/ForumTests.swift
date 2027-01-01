import XCTest
@testable import VivaNative

final class ForumTests: XCTestCase {
    func api() -> ForumAPI {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        return ForumAPI(session: URLSession(configuration: config))
    }
    func testRequestNeverUsesUntrustedPaginationOrigin() throws {
        let request = try api().request(path: "discussions", query: [.init(name: "filter[q]", value: "中文 & tag:community"), .init(name: "page[offset]", value: "20")], token: "secret")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.url?.host, "bbs2.viva-la-vita.org")
        XCTAssertEqual(request.url?.path, "/api/discussions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token secret")
        XCTAssertThrowsError(try api().request(path: "https://example.org/steal", token: "secret"))
        XCTAssertThrowsError(try api().request(path: "../token"))
    }
    func testDecodeRelationshipsNullFieldsAndHTTPNextLink() async throws {
        let doc = try await api().discussions(token: nil)
        let topic = Topic(try XCTUnwrap(doc.data.first), in: doc)
        XCTAssertEqual(topic.author?.displayName, "夏日读者")
        XCTAssertEqual(topic.tags.first?.text("name"), "社区交流")
        XCTAssertTrue(doc.hasNext)
        let second = try await api().discussions(offset: 3, token: nil)
        XCTAssertEqual(second.data.first?.id, "4")
        XCTAssertFalse(second.hasNext)
    }
    func testLoginFailureAndSuccess() async throws {
        do { _ = try await api().login("reader", password: "wrong"); XCTFail("Invalid password accepted") }
        catch ForumError.unauthorized { }
        let session = try await api().login("reader", password: "fixture")
        XCTAssertEqual(session.userId, 1)
        XCTAssertFalse(session.token.isEmpty)
    }
    func testPublishAndReplyRelationships() async throws {
        let result = try await api().publish(title: "测试讨论", content: "测试正文", tags: ["1", "3"], token: "fixture")
        XCTAssertEqual(result.data.first?.text("title"), "测试讨论")
        let body = ForumAPI.discussionBody(title: "Title", content: "Content", tags: ["1", "3"])
        let data = try XCTUnwrap(body["data"] as? [String: Any])
        let relationships = try XCTUnwrap(data["relationships"] as? [String: Any])
        let tags = try XCTUnwrap(relationships["tags"] as? [String: Any])
        XCTAssertEqual((tags["data"] as? [[String: String]])?.count, 2)
        let reply = try await api().reply(content: "测试回复", discussionID: "1", token: "fixture")
        XCTAssertTrue(reply.data.first?.text("contentHtml").contains("测试回复") == true)
    }
    func testValidationErrorKeepsServerExplanation() async throws {
        do { _ = try await api().reply(content: "REJECT", discussionID: "1", token: "fixture"); XCTFail("Should reject") }
        catch { XCTAssertTrue(error.localizedDescription.contains("草稿应当保留")) }
    }
    func testLikesUseRelationshipAndToggleBothWays() async throws {
        let client = api()
        let liked = try await client.update(type: "posts", id: "1", attributes: ["isLiked": true], token: "fixture")
        XCTAssertTrue(liked.data.first?.isLiked(by: 1) == true)
        let unliked = try await client.update(type: "posts", id: "1", attributes: ["isLiked": false], token: "fixture")
        XCTAssertFalse(unliked.data.first?.isLiked(by: 1) == true)
    }
    func testMultipartPreservesBinaryAndSanitizesHeaderInjection() throws {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data([0, 255, 10, 13, 128]); try bytes.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let output = try MultipartFile.create(source: input, filename: "a\"\r\nInjected: yes.mp4", mime: "video/mp4", boundary: "boundary-test")
        defer { try? FileManager.default.removeItem(at: output) }
        let body = try Data(contentsOf: output)
        XCTAssertNotNil(body.range(of: bytes))
        XCTAssertNotNil(body.range(of: Data("name=\"files[]\"".utf8)))
        XCTAssertNil(body.range(of: Data("\r\nInjected:".utf8)))
        XCTAssertTrue(body.suffix(21).contains(45))
        XCTAssertTrue(String(decoding: body.suffix(21), as: UTF8.self).hasSuffix("--boundary-test--\r\n"))
    }
    func testUploadReturnsServerBBCode() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try Data([0, 1, 2, 3]).write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        let resource = try await api().upload(UploadFile(url: url, name: "clip.mp4", mime: "video/mp4", bytes: 4), token: "fixture", progress: { _ in })
        XCTAssertEqual(resource.type, "files")
        XCTAssertTrue(resource.text("bbcode").hasPrefix("[upl-image-preview"))
    }
    func testNativeParserRetainsTextLinkImageAndSpoilerWithoutScripts() {
        let blocks = NativeHTML.parse("<h2>标题</h2><p>前文<strong>加粗</strong><a href='/d/1'>链接</a></p><script>alert('bad')</script><img src='/assets/test.png' alt='测试图'><details><summary>隐藏</summary>秘密</details><video src='https://example.org/v.mp4'></video>")
        XCTAssertEqual(blocks.count, 5)
        XCTAssertTrue(blocks.contains { $0.kind == .image && $0.url?.scheme == "https" })
        XCTAssertTrue(blocks.contains { $0.kind == .spoiler })
        XCTAssertFalse(blocks.map { String($0.text.characters) }.joined().contains("alert"))
        XCTAssertNil(NativeHTML.safeURL("javascript:alert(1)"))
        XCTAssertNil(NativeHTML.safeURL("file:///etc/passwd"))
        XCTAssertEqual(NativeHTML.safeURL("http://bbs.viva-la-vita.org/d/1")?.scheme, "https")
        let nested = NativeHTML.parse("<blockquote><img src='/a.png'></blockquote><details><video src='https://example.org/v.mp4'></video></details>")
        XCTAssertEqual(NativeHTML.parse(nested[0].nestedHTML).first?.kind, .image)
        XCTAssertEqual(NativeHTML.parse(nested[1].nestedHTML).first?.kind, .video)
        let attachment = NativeHTML.parse("<div data-fof-upload-download-uuid='5d36f690-e55b-4c36-9018-078886690009'><div>document.pdf</div></div>")
        XCTAssertEqual(attachment.first?.kind, .attachment)
    }
    func testReplyTargetIsAPostAndNotAnOrdinaryMention() {
        let html = "<p><a class='PostMention' data-id='9021' href='/d/45-title/2'>@ograph</a> 对呀</p>"
        let parsed = ReplyContent(html: html)
        XCTAssertEqual(parsed.target?.name, "ograph")
        XCTAssertEqual(parsed.target?.discussion, "45")
        XCTAssertEqual(parsed.target?.number, 2)
        XCTAssertEqual(TopicPreview(html: parsed.body).excerpt.trimmingCharacters(in: .whitespacesAndNewlines), "对呀")
        let ordinary = "<p><a class='UserMention' href='/u/reader'>reader</a> 你好</p>"
        XCTAssertNil(ReplyContent(html: ordinary).target)
        XCTAssertEqual(ReplyContent(html: ordinary).body, ordinary)
        XCTAssertNil(ReplyContent(html: "<blockquote>\(html)</blockquote>").target)
        XCTAssertNil(ReplyContent(html: "<p>原文</p>\(html)").target)
        XCTAssertNil(ReplyContent(html: "<details>\(html)</details>").target)
    }
    func testPostIDIsNotAFloor() {
        let reply = ReplyContent(html: "<p><a class='PostMention' data-id='4008'>作者</a>内容</p>")
        XCTAssertEqual(reply.target?.name, "作者")
        XCTAssertNil(reply.target?.number)
    }
    func testReplyPreviewKeepsVisibleImagesWithoutQuoteOrSpoiler() {
        let html = """
        <blockquote><img src="/quote.jpg"></blockquote>
        <p>图片回复<img class="emoji" src="/smile.png" alt="🙂"></p>
        <a href="/view"><img src="/visible.jpg"></a>
        <details><img src="/secret.jpg"></details>
        <img src="data:image/gif;base64,AA==" data-src="/second.jpg">
        """
        let preview = TopicPreview(html: html)
        XCTAssertTrue(preview.excerpt.contains("图片回复"))
        XCTAssertEqual(preview.images.map(\.lastPathComponent), ["visible.jpg", "second.jpg"])
    }
    func testImageOnlyReplyKeepsLazyLoadedSource() {
        let preview = TopicPreview(html: "<p><img data-original='/assets/reply.jpg'></p>")
        XCTAssertTrue(preview.excerpt.isEmpty)
        XCTAssertEqual(preview.images.map(\.absoluteString), ["https://bbs2.viva-la-vita.org/assets/reply.jpg"])
    }
    func testPreviewKeepsHiddenContentClosedAndLegacyBookmarksDecode() async throws {
        let preview = TopicPreview(html: "<p>公开摘要</p><details>秘密<img src='/secret.png'></details><img src='/visible.png'><video src='https://example.org/v.mp4'></video><script>bad()</script>")
        XCTAssertEqual(preview.excerpt, "公开摘要")
        XCTAssertEqual(preview.images.map(\.lastPathComponent), ["visible.png"])
        XCTAssertEqual(preview.videos, 1)
        let doc = try await api().discussions(token: nil)
        let topic = Topic(try XCTUnwrap(doc.data.first), in: doc)
        XCTAssertEqual(topic.preview?.excerpt, "分享生活里的小事，也听听彼此的故事。")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(topic)) as? [String: Any])
        legacy.removeValue(forKey: "preview")
        XCTAssertNil(try JSONDecoder().decode(Topic.self, from: JSONSerialization.data(withJSONObject: legacy)).preview)
    }
    @MainActor func testReadingHistoryIsBoundedDeduplicatedAndAccountIsolated() async throws {
        let defaults = UserDefaults(suiteName: "VivaNative.HistoryTests")!
        defer { defaults.removePersistentDomain(forName: "VivaNative.HistoryTests") }
        let store = AppStore(api: api(), defaults: defaults, restoreSession: false)
        let doc = try await api().discussions(token: nil)
        let first = Topic(try XCTUnwrap(doc.data.first), in: doc)
        store.remember(first); store.remember(first)
        XCTAssertEqual(store.history.count, 1)
        store.session = LoginSession(token: "fixture", userId: 42); store.loadBookmarks()
        XCTAssertTrue(store.history.isEmpty)
        store.session = nil; store.loadBookmarks(); XCTAssertEqual(store.history.first?.id, first.id)
        store.clearHistory(); store.loadBookmarks(); XCTAssertTrue(store.history.isEmpty)
    }
    func testProfileQueriesUseDedicatedAuthorFilterForBothAccounts() async throws {
        let client = api()
        for (id, title, text) in [("1", "夏日读者自己的主题", "这是当前账号在别人主题下的回复。"), ("2", "其他账号的主题", "这是另一个账号的回复。")] {
            let member = try await client.member(id: id, token: nil)
            let topics = try await client.discussions(token: nil, author: member)
            XCTAssertEqual(topics.data.count, 1); XCTAssertEqual(topics.data.first?.text("title"), title)
            XCTAssertEqual(topics.data.first?.related("user"), [id])
            let posts = try await client.memberPosts(author: member, token: nil)
            XCTAssertEqual(posts.data.count, 1); XCTAssertTrue(posts.data.first?.text("contentHtml").contains(text) == true)
            let more = try await client.memberPosts(author: member, offset: 20, token: nil)
            XCTAssertTrue(more.data.isEmpty)
            let detail = try await client.memberPost(id: try XCTUnwrap(posts.data.first?.id), authorID: id, token: nil)
            XCTAssertEqual(detail.data.first?.related("user"), [id])
            XCTAssertTrue(detail.data.first?.text("contentHtml").contains(text) == true)
        }
    }
    func testProfileRejectsForeignAuthorsAndEmptyIdentity() async throws {
        let client = api(); let member = try await client.member(id: "1", token: nil)
        do { _ = try await client.discussions(token: "mismatched-author", author: member); XCTFail("Foreign topics accepted") } catch { XCTAssertTrue(error.localizedDescription.contains("不匹配")) }
        do { _ = try await client.memberPosts(author: member, token: "mismatched-author"); XCTFail("Foreign replies accepted") } catch { XCTAssertTrue(error.localizedDescription.contains("不匹配")) }
        do { _ = try await client.memberPost(id: "502", authorID: "1", token: nil); XCTFail("Foreign post opened") } catch { XCTAssertTrue(error.localizedDescription.contains("不匹配")) }
        do { _ = try await client.discussions(token: nil, author: Resource(type: "users", id: "1")); XCTFail("Blank author must not become a public feed") } catch { XCTAssertTrue(error.localizedDescription.contains("尚未加载")) }
    }
    @MainActor func testCurrentAccountDoesNotTrustStaleForumActor() async throws {
        let store = AppStore(api: api(), restoreSession: false)
        store.session = LoginSession(token: "synthetic-test-token", userId: 1)
        await store.refreshForum()
        XCTAssertEqual(store.forum?.related("actor"), ["2"])
        XCTAssertEqual(store.user?.id, "1")
        store.session = LoginSession(token: "synthetic-second-token", userId: 2)
        await store.refreshForum(); XCTAssertEqual(store.user?.id, "2")
        store.session = nil; await store.refreshForum(); XCTAssertNil(store.user)
    }
    @MainActor func testBookmarksAndDraftsAreAccountIsolated() throws {
        let suite = "VivaNative.Unit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(api: api(), defaults: defaults, restoreSession: false)
        store.saveDraft("Guest draft", id: "1")
        store.session = LoginSession(token: "fixture", userId: 42)
        XCTAssertEqual(store.draft("1"), "")
        store.saveDraft("Member draft", id: "1")
        store.session = nil
        XCTAssertEqual(store.draft("1"), "Guest draft")
    }
}
