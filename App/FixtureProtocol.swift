#if DEBUG
import Foundation

/// Isolated, synthetic forum for simulator tests. Never calls the public forum.
final class FixtureProtocol: URLProtocol {
    static let lock = NSLock()
    static var lastRequest: URLRequest?
    static var newTopics: [[String: Any]] = []
    static var replies: [[String: Any]] = []
    static var users: [[String: Any]] { [["type": "users", "id": "1", "attributes": ["username": "reader", "displayName": "夏日读者", "avatarUrl": NSNull(), "discussionCount": 12, "commentCount": 86, "nickname": "夏日读者", "email": "reader@example.test", "bio": "记录日常，认真回应每一次相遇。", "joinTime": "2024-05-21T09:00:00+00:00"]]] }
    static var otherUser: [String: Any] { ["type": "users", "id": "2", "attributes": ["username": "另一个 account", "displayName": "另一位成员", "discussionCount": 1, "commentCount": 1]] }
    static func tags(_ authenticated: Bool) -> [[String: Any]] {
        [("1", "社区交流", "community", true), ("2", "使用心得", "notes", true), ("3", "经验分享", "sharing", false)].map { id, name, slug, primary in
            ["type": "tags", "id": id, "attributes": ["name": name, "slug": slug, "description": "分享想法，认真交流。", "isPrimary": primary, "position": Int(id) ?? 0, "discussionCount": 24, "canStartDiscussion": authenticated, "canAddToDiscussion": authenticated]]
        }
    }
    static func topic(_ id: String, title: String = "欢迎来到原生社区客户端", authenticated: Bool, authorID: String = "1") -> [String: Any] {
        ["type": "discussions", "id": id, "attributes": ["title": title, "commentCount": 25, "lastPostedAt": "2026-11-25T10:00:00+00:00", "createdAt": "2026-11-24T09:00:00+00:00", "canReply": authenticated, "canRename": authenticated, "canHide": authenticated, "canDelete": authenticated, "lastPostNumber": 99, "subscription": "none", "isSticky": id == "1"], "relationships": ["user": ["data": ["type": "users", "id": authorID]], "firstPost": ["data": ["type": "posts", "id": "preview" + id]], "tags": ["data": [["type": "tags", "id": id == "2" ? "2" : "1"]]]]]
    }
    static func post(_ id: String, content: String? = nil, authenticated: Bool, authorID: String = "1") -> [String: Any] {
        ["type": "posts", "id": id, "attributes": ["number": Int(id) ?? 1, "contentType": "comment", "contentHtml": content ?? "<p>这是用于界面测试的示例内容，不是真实论坛帖子。</p><p>在这里，可以阅读讨论、收藏话题，也可以通过原生编辑器参与交流。</p><blockquote>把阅读体验交还给内容。</blockquote><p><strong>粗体内容</strong>与普通文字都支持系统字体缩放。</p>", "createdAt": "2026-11-25T10:00:00+00:00", "canLike": authenticated, "canEdit": authenticated, "canHide": authenticated, "canDelete": authenticated, "content": "可编辑的原始正文", "likesCount": 2, "isLiked": false], "relationships": ["discussion": ["data": ["type": "discussions", "id": "1"]], "user": ["data": ["type": "users", "id": authorID]]]]
    }
    static var samplePoll: [String: Any] { ["type": "polls", "id": "7", "attributes": ["question": "你更喜欢哪种阅读方式？", "canVote": true, "canChangeVote": true, "allowChangeVote": true, "allowMultipleVotes": false, "maxVotes": 1, "voteCount": 12], "relationships": ["options": ["data": [["type": "poll_options", "id": "71"], ["type": "poll_options", "id": "72"]]]]] }
    static var pollOptions: [[String: Any]] { [("71", "清爽浅色", 8), ("72", "舒适深色", 4)].map { id, answer, count in ["type": "poll_options", "id": id, "attributes": ["answer": answer, "voteCount": count]] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let url = request.url!
        let path = url.path
        if url.host == "bbs.viva-la-vita.org", path == "/" {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/html"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"csrfToken":"synthetic-video-csrf"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.host == "fixture.invalid", let data = Self.previewImage(url.lastPathComponent) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self); return
        }
        let auth = request.value(forHTTPHeaderField: "Authorization") != nil
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String { query.first { $0.name == key }?.value ?? "" }
        let offset = Int(value("page[offset]")) ?? 0
        var payload: [String: Any] = [:]
        var code = 200
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            bodyData = data
        }
        var captured = request; captured.httpBody = bodyData; Self.lastRequest = captured
        let body = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let previewPosts: [[String: Any]] = [
            ["type": "posts", "id": "preview1", "attributes": ["contentHtml": "<p>分享生活里的小事，也听听彼此的故事。</p>"]],
            ["type": "posts", "id": "preview2", "attributes": ["contentHtml": "<p>留下一路的风景，用照片和视频记录日常。</p><img src='https://fixture.invalid/mountain.jpg'><img src='https://fixture.invalid/lake.jpg'><video src='https://fixture.invalid/trip.mp4'></video>"]],
            ["type": "posts", "id": "preview3", "attributes": ["contentHtml": "<p>一起把社区用得更顺手，让阅读保持轻松。</p>"]]
        ]
        let included = Self.users + [Self.otherUser] + Self.tags(auth) + previewPosts
        let actorData: Any = auth ? ["type": "users", "id": "2"] as Any : NSNull()
        if path.hasSuffix("/token") {
            if body["password"] as? String == "wrong" { code = 401; payload = ["errors": [["code": "invalid_credentials"]]] }
            else { payload = ["token": body["identification"] as? String == "second" ? "synthetic-second-token" : "synthetic-test-token", "userId": body["identification"] as? String == "second" ? 2 : 1] }
        } else if path.hasSuffix("/api") || path.hasSuffix("/api/") {
            payload = ["data": ["type": "forums", "id": "1", "attributes": ["title": "生如夏花论坛", "canStartDiscussion": auth, "fof-upload.canUpload": auth, "maxSecondaryTags": "3", "minSecondaryTags": "0", "discussionPollsEnabled": true, "canStartPolls": auth, "pollMaxOptions": 10, "allowSignUp": true, "flectar-turnstile.signup": ProcessInfo.processInfo.arguments.contains("--signup-verification")], "relationships": ["actor": ["data": actorData]]], "included": included]
        } else if path.hasSuffix("/tags") { payload = ["data": Self.tags(auth)] }
        else if path.hasSuffix("/users"), request.httpMethod == "POST" {
            var user = Self.users[0]; user["attributes"] = (body["data"] as? [String: Any])?["attributes"] ?? [:]; payload = ["data": user]
        } else if path.hasSuffix("/users") { payload = ["data": Self.users] }
        else if path.hasSuffix("/avatar") { payload = ["data": Self.users[0]] }
        else if path.contains("/users/") {
            if url.lastPathComponent == "1" {
                var user = Self.users[0]
                if let attrs = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] {
                    var previous = user["attributes"] as! [String: Any]; previous.merge(attrs) { _, new in new }; user["attributes"] = previous
                }
                payload = ["data": user]
            }
            else if url.lastPathComponent == "2" { payload = ["data": Self.otherUser] }
            else { code = 404; payload = ["errors": [["detail": "账号不存在。"]]] }
        }
        else if path.hasSuffix("/notifications") {
            if ProcessInfo.processInfo.arguments.contains("--notification-fixture") {
                payload = ["data": [["type": "notifications", "id": "9", "attributes": ["contentType": "postLiked", "isRead": false, "createdAt": "2026-11-26T10:00:00+00:00"], "relationships": ["fromUser": ["data": ["type": "users", "id": "2"]], "subject": ["data": ["type": "posts", "id": "3"]]]]], "included": included + [Self.post("3", authenticated: auth), Self.topic("1", authenticated: auth)]]
            } else { payload = ["data": []] }
        }
        else if path.contains("/notifications/") { payload = ["data": ["type": "notifications", "id": "9", "attributes": ["isRead": true]]] }
        else if path.contains("/polls/") { payload = ["data": Self.samplePoll, "included": Self.pollOptions] }
        else if path.hasSuffix("/fof/upload") {
            if !auth { code = 401 }
            else { payload = ["data": [["type": "files", "id": "test-attachment", "attributes": ["baseName": "test-photo.jpg", "url": "https://bbs.viva-la-vita.org/assets/test-photo.jpg", "bbcode": "[upl-image-preview url=https://bbs.viva-la-vita.org/assets/test-photo.jpg]", "size": 4]]]] }
        }
        else if path.hasSuffix("/discussions"), request.httpMethod == "POST" {
            if !auth { code = 401 }
            else {
                let attributes = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] ?? [:]
                if (attributes["content"] as? String)?.contains("REJECT") == true { code = 422; payload = ["errors": [["detail": "测试校验失败，草稿应当保留。"]]] }
                else {
                    let topic = Self.topic("100", title: attributes["title"] as? String ?? "新讨论", authenticated: true)
                    Self.newTopics.insert(topic, at: 0); payload = ["data": topic, "included": included]
                }
            }
        } else if path.hasSuffix("/discussions") {
            let list = offset == 0 ? Self.newTopics + [Self.topic("1", authenticated: auth), Self.topic("2", title: "怎样让手机阅读更舒服？", authenticated: auth), Self.topic("3", title: "一个很长的标题：当系统字体放大以后，讨论列表仍然应该清晰呈现内容和操作", authenticated: auth)] : [Self.topic("4", title: "第二页的讨论", authenticated: auth)]
            let q = value("filter[q]")
            payload = ["data": q == "no-results" ? [] : list, "included": included, "links": offset == 0 && q != "no-results" ? ["next": "http://bbs.viva-la-vita.org/discussions?page[offset]=3"] : [:]]
        } else if path.contains("/discussions/") {
            var topic = Self.newTopics.first(where: { $0["id"] as? String == url.lastPathComponent }) ?? Self.topic(url.lastPathComponent, authenticated: auth)
            if let attrs = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] { var previous = topic["attributes"] as! [String: Any]; previous.merge(attrs) { _, new in new }; topic["attributes"] = previous }
            payload = ["data": topic, "included": included]
        }
        else if path.hasSuffix("/posts"), request.httpMethod == "POST" {
            if !auth { code = 401 }
            else {
                let attrs = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] ?? [:]
                let raw = attrs["content"] as? String ?? ""
                if raw.contains("REJECT") { code = 422; payload = ["errors": [["detail": "测试校验失败，草稿应当保留。"]]] }
                else {
                    let escaped = raw.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    let p = Self.post("99", content: "<p>\(escaped)</p>", authenticated: true)
                    Self.replies.append(p); payload = ["data": p, "included": included]
                }
            }
        } else if path.hasSuffix("/posts") {
            payload = ["data": offset == 0 ? [Self.post("1", authenticated: auth), Self.post("2", authenticated: auth)] : [Self.post("3", content: "<p>这是后续楼层。</p>", authenticated: auth)] + Self.replies, "included": included, "links": offset == 0 ? ["next": "http://bbs.viva-la-vita.org/posts?page[offset]=2"] : [:]]
        } else if path.contains("/posts/") {
            var post = Self.post(url.lastPathComponent, authenticated: auth)
            let requested = ((body["data"] as? [String: Any])?["attributes"] as? [String: Any])?["isLiked"] as? Bool ?? false
            var attrs = post["attributes"] as! [String: Any]; attrs["likesCount"] = requested ? 3 : 2; post["attributes"] = attrs
            var relationships = post["relationships"] as! [String: Any]
            relationships["likes"] = ["data": requested ? [["type": "users", "id": "1"]] : []]
            post["relationships"] = relationships
            if let attrs = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] {
                var previous = post["attributes"] as! [String: Any]; previous.merge(attrs) { _, new in new }
                if let text = attrs["content"] as? String { previous["contentHtml"] = "<p>" + text.replacingOccurrences(of: "<", with: "&lt;") + "</p>" }
                post["attributes"] = previous
            }
            payload = ["data": post, "included": included]
        }
        else { code = 404; payload = ["errors": [["detail": "测试接口不存在。"]]] }
        let author = value("filter[author]")
        let mismatched = request.value(forHTTPHeaderField: "Authorization") == "Token mismatched-author"
        if request.httpMethod == "GET" && path.hasSuffix("/discussions") && !author.isEmpty {
            let all = [Self.topic("501", title: "夏日读者自己的主题", authenticated: auth), Self.topic("502", title: "其他账号的主题", authenticated: auth, authorID: "2")]
            let id = author == "reader" ? "1" : (author == "另一个 account" ? "2" : "")
            let selected = all.filter { (($0["relationships"] as? [String: Any])?["user"] as? [String: Any])?["data"] as? [String: String] == ["type": "users", "id": id] }
            payload = ["data": mismatched ? all : (offset == 0 ? selected : []), "included": included]
        }
        let mixedReply = "<p><a class='PostMention' href='/d/1/2' data-id='2'>另一位成员</a>这是当前账号在别人主题下的回复。</p><img src='https://fixture.invalid/mountain.jpg'><img data-src='https://fixture.invalid/lake.jpg'>"
        let imageReply = "<p><img data-original='https://fixture.invalid/lake.jpg' alt='湖景照片'></p>"
        if request.httpMethod == "GET" && path.hasSuffix("/posts") && !author.isEmpty {
            let own = Self.post("501", content: mixedReply, authenticated: auth)
            let other = Self.post("502", content: "<p>这是另一个账号的回复。</p>", authenticated: auth, authorID: "2")
            var selected = author == "reader" ? [own] : (author == "另一个 account" ? [other] : [])
            if author == "reader" && ProcessInfo.processInfo.arguments.contains("--image-replies") {
                selected.insert(Self.post("503", content: imageReply, authenticated: auth), at: 0)
            }
            payload = ["data": mismatched ? [own, other] : (offset == 0 ? selected : []), "included": included]
        }
        if request.httpMethod == "GET" && path.hasSuffix("/posts/501") {
            payload = ["data": Self.post("501", content: mixedReply, authenticated: auth), "included": included + [Self.topic("1", title: "其他人发起的讨论", authenticated: auth, authorID: "2")]]
        }
        if request.httpMethod == "GET" && path.hasSuffix("/posts/503") {
            payload = ["data": Self.post("503", content: imageReply, authenticated: auth), "included": included + [Self.topic("1", authenticated: auth)]]
        }
        if request.httpMethod == "GET" && path.hasSuffix("/posts/502") {
            payload = ["data": Self.post("502", content: "<p>这是另一个账号的回复。</p>", authenticated: auth, authorID: "2"), "included": included]
        }
        if ProcessInfo.processInfo.arguments.contains("--attachment-video"), path.hasSuffix("/posts"), request.httpMethod == "GET", author.isEmpty {
            let attachment = """
            <div class="ButtonGroup" data-fof-upload-download-uuid="123e4567-e89b-12d3-a456-426614174000.10001.1800000000.abcdefghijklmnopqrstuv0123456789"><div class="Button hasIcon Button--icon Button--primary"><i></i></div><div class="Button"><span class="fof-upload-download-label">sample-attachment.mp4</span></div><div class="Button">29MB</div></div>
            """
            payload = ["data":[Self.post("1", content: attachment, authenticated: auth)], "included":included]
        }
        if ProcessInfo.processInfo.arguments.contains("--video-fixture"), path.hasSuffix("/posts"), request.httpMethod == "GET", author.isEmpty {
            let sample = Self.post("1", content: "<p>视频播放与下载测试</p><a href='https://fixture.invalid/test-pattern.mp4'>演示视频</a>", authenticated: auth)
            payload = ["data": [sample], "included": included]
        }
        if ProcessInfo.processInfo.arguments.contains("--reply-context"), path.hasSuffix("/posts"), request.httpMethod == "GET", author.isEmpty, offset == 0 {
            let first = Self.post("1", content: "<p>周末拍了几张湖边的照片。</p>", authenticated: auth)
            let second = Self.post("2", content: "<p>喜欢湖面上的倒影，早上拍的吗？</p>", authenticated: auth, authorID: "2")
            let third = Self.post("3", content: "<p><a class='PostMention' href='/d/1/2' data-id='2'>另一位成员</a> 是的，日出后不久拍的。</p>", authenticated: auth)
            payload = ["data": [first, second, third], "included": included]
        }
        if ProcessInfo.processInfo.arguments.contains("--poll-fixture"), path.hasSuffix("/posts"), request.httpMethod == "GET", offset == 0, var list = payload["data"] as? [[String: Any]], !list.isEmpty {
            var relationships = list[0]["relationships"] as? [String: Any] ?? [:]; relationships["polls"] = ["data": [["type": "polls", "id": "7"]]]; list[0]["relationships"] = relationships
            payload["data"] = list; payload["included"] = included + [Self.samplePoll] + Self.pollOptions
        }
        if request.httpMethod == "GET" && value("filter[q]").lowercased() == "swift" {
            var topic = Self.topic("1", title: "我的 Swift 学习笔记", authenticated: auth)
            var rel = topic["relationships"] as! [String: Any]
            rel["mostRelevantPost"] = ["data": ["type":"posts","id":"42"]]
            topic["relationships"] = rel
            let match = Self.post("42", content: "<p>现在用 Swift 写了一个离线阅读器，地铁里也能看文章了。</p>", authenticated: auth, authorID: "2")
            let another = Self.post("3", content: "<p>推荐从 Swift 的官方教程开始。</p>", authenticated: auth)
            if path.hasSuffix("/discussions") {
                payload = ["data": [topic], "included": included + [match]]
            } else if path.hasSuffix("/posts") {
                payload = ["data": [match, another], "included": included + [topic]]
            }
        }
        if path.hasSuffix("/posts") && value("page[near]") == "42" && value("sort").isEmpty {
            var window: [[String: Any]] = []
            for number in 32...51 {
                let isMatch = number == 42
                let html: String = isMatch ? "<p>现在用 Swift 写了一个离线阅读器，地铁里也能看文章了。</p>" : "<p>社区阅读与交流。</p>"
                let authorID: String = isMatch ? "2" : "1"
                let row = Self.post(String(number), content: html, authenticated: auth, authorID: authorID)
                window.append(row)
            }
            payload = ["data": window, "included": included, "links": ["prev": "https://bbs.viva-la-vita.org/posts?page[offset]=0"]]
        }
        if ProcessInfo.processInfo.arguments.contains("--profile-video"), path.hasSuffix("/posts"), author == "reader" {
            let sample = Self.post("504", content: "<video src='https://fixture.invalid/test-pattern.mp4'></video>", authenticated: auth)
            payload = ["data": [sample], "included": included + [Self.topic("1", title: "分享今天的小片段", authenticated: auth)]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
#endif
