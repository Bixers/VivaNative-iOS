import Foundation
import ImageIO

final class OriginGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, ForumSite.sameOrigin(task.originalRequest?.url, url), url.path == "/api" || url.path.hasPrefix("/api/") else {
            completionHandler(nil); return
        }
        completionHandler(request)
    }
}

struct ForumAPI {
    static let baseURL = ForumSite.mirror.api
    let injectedSession: URLSession?
    var session: URLSession { injectedSession ?? ForumNetwork.shared.current.api }
    let cache: ReadingCache
    init(session: URLSession? = nil, cache: ReadingCache? = nil) {
        injectedSession = session
        self.cache = cache ?? (session == nil ? .shared : ReadingCache())
    }
    func fetchImage(_ url: URL, token: String? = nil) async throws -> (Data, URLResponse) {
        // Token only partitions cache entries. Never send it to an image host.
        let key = await cache.key(url, token: token, kind: .image)
        if let data = await cache.read(key), let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            return (data, response)
        }
        let result: (Data, URLResponse)
        if let injectedSession { result = try await injectedSession.data(from: url) }
        else { result = try await ForumNetwork.shared.read(URLRequest(url: url), image: true) }
        if let source = CGImageSourceCreateWithData(result.0 as CFData, nil), CGImageSourceGetCount(source) > 0 {
            await cache.save(result.0, for: key, response: result.1)
        }
        return result
    }
    func request(path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil, token: String? = nil) throws -> URLRequest {
        // Build with the preferred origin. The transport selects the final host.
        // The server's pagination links currently use http:// and omit /api; never follow them.
        guard !path.contains("://"), !path.contains(".."), !path.hasPrefix("/") else { throw ForumError.message("无效的接口路径。") }
        var components = URLComponents(url: path.isEmpty ? Self.baseURL : Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        request.setValue("VivaNative/1.0 (iOS; native Flarum client)", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }
    func send(path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil, token: String? = nil) async throws -> Data {
        let request = try request(path: path, query: query, method: method, body: body, token: token)
        let (data, _) = try await perform(request)
        let attributes = (body?["data"] as? [String: Any])?["attributes"] as? [String: Any]
        let progressOnly = attributes?.count == 1 && attributes?["lastReadPostNumber"] != nil
        if method != "GET", !progressOnly, !path.hasPrefix("notifications"), path != "token" {
            await cache.clear(documentsOnly: true)
        }
        return data
    }
    func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (data, response): (Data, URLResponse)
        if let injectedSession { (data, response) = try await injectedSession.data(for: request) }
        else if request.httpMethod == "GET" { (data, response) = try await ForumNetwork.shared.read(request) }
        else {
            (data, response) = try await ForumNetwork.shared.submit(request, manager: NodeManager.shared) { route, routed in
                try await route.api.data(for: routed)
            }
        }
        try validate(data, response)
        return (data, response)
    }
    func validate(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw ForumError.message("服务器没有返回有效响应，请重试。") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw ForumError.unauthorized }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let errors = json?["errors"] as? [[String: Any]] ?? []
            let details = errors.compactMap { $0["detail"] as? String }.joined(separator: "\n")
            let fallback: String
            switch http.statusCode {
            case 403: fallback = "论坛拒绝了此操作。请确认账号权限、邮箱验证及访问验证状态。"
            case 404: fallback = "内容不存在、已删除，或当前账号无权查看。"
            case 422: fallback = "提交内容未通过校验，请检查标题、正文和板块。"
            case 413: fallback = "文件超过论坛或服务器允许的大小，请压缩文件后重试。"
            case 429: fallback = "请求过于频繁，请稍后再试。"
            default: fallback = "连接失败（\(http.statusCode)），请稍后重试。"
            }
            throw ForumError.message(details.isEmpty ? fallback : details)
        }
    }
    func document(_ path: String, query: [URLQueryItem] = [], token: String? = nil) async throws -> Document {
        var request = try request(path: path, query: query, token: token)
        let eligible = ["discussions", "posts", "tags"].contains(path) ||
            path.hasPrefix("discussions/") || path.hasPrefix("posts/") || path.hasPrefix("users/")
        var key: ReadingCache.Key?
        if eligible, let url = request.url {
            let entry = await cache.key(url, token: token, kind: .document)
            key = entry
            if ReadingCache.forceNetwork { request.cachePolicy = .reloadIgnoringLocalCacheData }
            if let data = await cache.read(entry) {
                if let doc = try? JSONDecoder().decode(Document.self, from: data) { return doc }
                await cache.remove(entry)
            }
        }
        let (data, response) = try await perform(request)
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else {
            throw ForumError.message("论坛返回了无法识别的数据，可能需要完成访问验证。请稍后重试。")
        }
        if let key { await cache.save(data, for: key, response: response) }
        return document
    }
    func login(_ identification: String, password: String) async throws -> LoginSession {
        let data = try await send(path: "token", method: "POST", body: ["identification": identification, "password": password, "remember": true])
        return try JSONDecoder().decode(LoginSession.self, from: data)
    }
    func discussions(query: String = "", tag: String? = nil, sort: String = "-lastPostedAt", offset: Int = 0, token: String?, author: Resource? = nil, subscription: String? = nil) async throws -> Document {
        let filter = query
        var params = [URLQueryItem(name: "page[limit]", value: "20"), URLQueryItem(name: "page[offset]", value: String(offset)), URLQueryItem(name: "sort", value: sort), URLQueryItem(name: "include", value: "user,tags,lastPostedUser,firstPost")]
        if !filter.isEmpty { params.append(.init(name: "filter[q]", value: filter)) }
        if sort == "front" { params.removeAll { $0.name == "sort" } }
        if let tag, !tag.isEmpty { params.append(.init(name: "filter[tag]", value: tag)) }
        if let author {
            params.append(.init(name: "filter[author]", value: try Self.authorName(author)))
        }
        if let subscription { params.append(.init(name: "filter[subscription]", value: subscription)) }
        let doc = try await document("discussions", query: params, token: token)
        if let author { try Self.requireAuthor(doc, id: author.id) }
        return doc
    }
    func member(id: String, token: String?) async throws -> Resource {
        guard !id.isEmpty, id.allSatisfy({ $0.isNumber }) else { throw ForumError.message("账号资料尚未加载，请重试。") }
        let doc = try await document("users/\(id)", token: token)
        guard let user = doc.data.first, user.type == "users", user.id == id else {
            throw ForumError.message("服务器返回的账号资料不匹配，请重试。")
        }
        _ = try Self.authorName(user)
        return user
    }
    private static func authorName(_ user: Resource) throws -> String {
        let name = user.text("username")
        guard user.type == "users", !user.id.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ForumError.message("账号资料尚未加载，请重试。")
        }
        return name
    }
    static func requireAuthor(_ doc: Document, id: String) throws {
        guard doc.data.allSatisfy({ $0.related("user") == [id] }) else {
            throw ForumError.message("论坛返回的内容与此账号不匹配，已停止显示。请重试。")
        }
    }
    func memberPosts(author: Resource, offset: Int = 0, token: String?) async throws -> Document {
        let doc = try await document("posts", query: [
            .init(name: "filter[author]", value: try Self.authorName(author)),
            .init(name: "filter[type]", value: "comment"), .init(name: "sort", value: "-createdAt"),
            .init(name: "page[offset]", value: String(offset)), .init(name: "page[limit]", value: "20"),
            .init(name: "include", value: "user,discussion")
        ], token: token)
        try Self.requireAuthor(doc, id: author.id)
        return doc
    }
    func memberPost(id: String, authorID: String, token: String?) async throws -> Document {
        let doc = try await document("posts/\(id)", query: [.init(name: "include", value: "user,discussion")], token: token)
        guard doc.data.count == 1, doc.data.first?.id == id, doc.data.first?.type == "posts" else {
            throw ForumError.message("这条发言已不存在或无法查看。")
        }
        try Self.requireAuthor(doc, id: authorID)
        return doc
    }
    static func discussionBody(title: String, content: String, tags: [String]) -> [String: Any] {
        ["data": ["type": "discussions", "attributes": ["title": title, "content": content], "relationships": ["tags": ["data": tags.map { ["type": "tags", "id": $0] }]]]]
    }
    static func replyBody(content: String, discussionID: String) -> [String: Any] {
        ["data": ["type": "posts", "attributes": ["content": content], "relationships": ["discussion": ["data": ["type": "discussions", "id": discussionID]]]]]
    }
    func publish(title: String, content: String, tags: [String], token: String, poll: PollDraft? = nil, maxPollOptions: Int = 10) async throws -> Document {
        var body = Self.discussionBody(title: title, content: content, tags: tags)
        if let poll {
            var resource = body["data"] as! [String: Any]
            var attributes = resource["attributes"] as! [String: Any]
            attributes["poll"] = try poll.attributes(maxOptions: maxPollOptions)
            resource["attributes"] = attributes; body["data"] = resource
        }
        let data = try await send(path: "discussions", method: "POST", body: body, token: token)
        return try JSONDecoder().decode(Document.self, from: data)
    }
    func reply(content: String, discussionID: String, token: String) async throws -> Document {
        let data = try await send(path: "posts", method: "POST", body: Self.replyBody(content: content, discussionID: discussionID), token: token)
        return try JSONDecoder().decode(Document.self, from: data)
    }
    func update(type: String, id: String, attributes: [String: Any], token: String) async throws -> Document {
        let data = try await send(path: "\(type)/\(id)", method: "PATCH", body: ["data": ["type": type, "id": id, "attributes": attributes]], token: token)
        return try JSONDecoder().decode(Document.self, from: data)
    }
}
