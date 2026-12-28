import Foundation

struct PollDraft: Codable, Equatable {
    var question = ""
    var answers = ["", ""]
    var multiple = false
    var allowChange = true
    var publicVotes = false
    var maxVotes = 2
    func attributes(maxOptions: Int) throws -> [String: Any] {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = answers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !question.isEmpty else { throw ForumError.message("请输入投票问题。") }
        guard options.count >= 2, options.count <= maxOptions else { throw ForumError.message("投票需要 2–\(maxOptions) 个选项。") }
        guard Set(options).count == options.count else { throw ForumError.message("投票选项不能重复。") }
        return ["question": question, "options": options.map { ["answer": $0] }, "publicPoll": publicVotes, "hideVotes": false,
                "allowChangeVote": allowChange, "allowMultipleVotes": multiple, "maxVotes": multiple ? min(max(2, maxVotes), options.count) : 1, "endDate": false]
    }
}

struct ForumPoll: Identifiable {
    var resource: Resource
    var options: [Resource]
    var selected: Set<String>
    var id: String { resource.id }
    init(_ resource: Resource, in document: Document) {
        self.resource = resource
        options = resource.related("options").compactMap { document.find("poll_options", $0) }
        selected = Set(resource.related("myVotes").compactMap { id in
            let vote = document.find("poll_votes", id)
            return vote?.related("option").first ?? vote?.attributes["optionId"]?.string
        })
    }
    var canVote: Bool { !resource.flag("hasEnded") && (selected.isEmpty ? resource.flag("canVote") : resource.flag("canChangeVote")) }
    func validate(_ choices: Set<String>) throws {
        guard canVote else { throw ForumError.message("当前不能修改此投票。") }
        guard !choices.isEmpty, choices.isSubset(of: Set(options.map(\.id))) else { throw ForumError.message("请选择有效的投票选项。") }
        let limit = resource.flag("allowMultipleVotes") ? (resource.count("maxVotes") > 0 ? resource.count("maxVotes") : options.count) : 1
        guard choices.count <= limit else { throw ForumError.message("最多可以选择 \(limit) 项。") }
    }
}

extension ForumAPI {
    func register(username: String, email: String, password: String, nickname: String) async throws -> Document {
        let data = try await send(path: "users", method: "POST", body: ["data": ["type": "users", "attributes": ["username": username, "email": email, "password": password, "nickname": nickname]]])
        return try JSONDecoder().decode(Document.self, from: data)
    }
    func updateAccount(id: String, attributes: [String: Any], currentPassword: String?, token: String) async throws -> Resource {
        var body: [String: Any] = ["data": ["type": "users", "id": id, "attributes": attributes]]
        if let currentPassword, !currentPassword.isEmpty { body["meta"] = ["password": currentPassword] }
        let data = try await send(path: "users/\(id)", method: "PATCH", body: body, token: token)
        let doc = try JSONDecoder().decode(Document.self, from: data)
        guard let user = doc.data.first, user.type == "users", user.id == id else { throw ForumError.message("账号更新响应不匹配，请刷新资料确认。") }
        return user
    }
    func uploadAvatar(_ image: Data, userID: String, token: String) async throws {
        let boundary = "VivaAvatar-" + UUID().uuidString
        var request = try request(path: "users/\(userID)/avatar", method: "POST", token: token)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"avatar\"; filename=\"avatar.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        data.append(image); data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = data
        let route = ForumNetwork.shared.current
        defer { withExtendedLifetime(route) {} }
        let (responseData, response) = try await (injectedSession ?? route.api).data(for: request)
        try validate(responseData, response)
        await cache.clear()
    }
    func delete(type: String, id: String, token: String) async throws {
        _ = try await send(path: "\(type)/\(id)", method: "DELETE", token: token)
    }
    func markAllRead(userID: String, token: String) async throws {
        _ = try await update(type: "users", id: userID, attributes: ["markedAllAsReadAt": true], token: token)
    }
    func vote(poll: ForumPoll, choices: Set<String>, token: String) async throws -> Document {
        try poll.validate(choices)
        let data = try await send(path: "polls/\(poll.id)/votes", method: "PATCH", body: ["data": ["optionIds": choices.sorted()]], token: token)
        return try JSONDecoder().decode(Document.self, from: data)
    }
    func posts(discussionID: String, offset: Int = 0, near: Int? = nil, token: String?) async throws -> Document {
        var query: [URLQueryItem] = [.init(name: "filter[discussion]", value: discussionID),
            .init(name: "page[limit]", value: "20"), .init(name: "include", value: "user,discussion,likes,polls,polls.options,polls.myVotes.option")]
        if let near, near > 1 {
            // Flarum disallows sort and other filters with page[near].
            query.append(.init(name: "page[near]", value: String(near)))
        } else {
            query.append(.init(name: "page[offset]", value: String(offset)))
            query.append(.init(name: "sort", value: "number"))
        }
        return try await document("posts", query: query, token: token)
    }
    func searchMembers(_ term: String, token: String?) async throws -> [Resource] {
        try await document("users", query: [.init(name: "filter[q]", value: term), .init(name: "page[limit]", value: "8")], token: token).data
    }
}

enum ForumLink {
    static func page(_ url: URL, tags: [Resource]) -> ForumPage? {
        guard AttachmentSession.isForumOrigin(url), url.user == nil, url.password == nil,
              !url.path(percentEncoded: true).lowercased().contains("%2f") else { return nil }
        if let target = destination(url) { return .topic(target.discussion, number: target.number) }
        let parts = url.path.split(separator: "/").map(String.init)
        if parts.isEmpty, let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value, !query.isEmpty {
            return .query(query)
        }
        guard parts.count == 2, parts[1] != ".", parts[1] != ".." else { return nil }
        if parts[0] == "u" { return .username(parts[1]) }
        if parts[0] == "t", let tag = tags.first(where: { $0.text("slug") == parts[1] }) { return .board(PageResource(tag)) }
        return nil
    }

    static func destination(_ url: URL) -> (discussion: String, number: Int?)? {
        guard AttachmentSession.isForumOrigin(url), url.user == nil, url.password == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "d", let id = parts[1].split(separator: "-").first, !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        return (String(id), parts.count > 2 ? Int(parts[2]) : nil)
    }
}
