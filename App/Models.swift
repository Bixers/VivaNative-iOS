import Foundation

enum JSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var int: Int? { if case .number(let v) = self { return Int(v) }; return string.flatMap(Int.init) }
    var bool: Bool { if case .bool(let v) = self { return v }; return false }
    var object: [String: JSONValue] { if case .object(let v) = self { return v }; return [:] }
    var array: [JSONValue] { if case .array(let v) = self { return v }; return [] }
}

struct Resource: Codable, Identifiable, Equatable {
    let type: String
    let id: String
    var attributes: [String: JSONValue] = [:]
    var relationships: [String: JSONValue] = [:]
    init(type: String, id: String, attributes: [String: JSONValue] = [:], relationships: [String: JSONValue] = [:]) {
        self.type = type; self.id = id; self.attributes = attributes; self.relationships = relationships
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        attributes = try c.decodeIfPresent([String: JSONValue].self, forKey: .attributes) ?? [:]
        relationships = try c.decodeIfPresent([String: JSONValue].self, forKey: .relationships) ?? [:]
    }
    func text(_ key: String) -> String { attributes[key]?.string ?? "" }
    func flag(_ key: String) -> Bool { attributes[key]?.bool ?? false }
    func count(_ key: String) -> Int { attributes[key]?.int ?? 0 }
    func related(_ key: String) -> [String] {
        guard let d = relationships[key]?.object["data"] else { return [] }
        if let id = d.object["id"]?.string { return [id] }
        return d.array.compactMap { $0.object["id"]?.string }
    }
}

struct Document: Decodable {
    var data: [Resource]
    var included: [Resource]
    var hasNext: Bool
    var nextOffset: Int?
    var previousOffset: Int?
    enum CodingKeys: String, CodingKey { case data, included, links }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try? c.decode([Resource].self, forKey: .data) { data = list }
        else if let one = try? c.decode(Resource.self, forKey: .data) { data = [one] }
        else { data = [] }
        included = try c.decodeIfPresent([Resource].self, forKey: .included) ?? []
        let links = (try? c.decode([String: JSONValue].self, forKey: .links)) ?? [:]
        hasNext = !(links["next"]?.string ?? "").isEmpty
        func offset(_ key: String) -> Int? {
            guard let value = links[key]?.string, let parts = URLComponents(string: value),
                  let raw = parts.queryItems?.first(where: { $0.name == "page[offset]" })?.value,
                  let number = Int(raw), number >= 0 else { return nil }
            return number
        }
        nextOffset = offset("next"); previousOffset = offset("prev")
    }
    func followingOffset(after offset: Int) -> Int? {
        guard hasNext, !data.isEmpty else { return nil }
        let candidate = nextOffset ?? (offset + data.count)
        return candidate > offset ? candidate : nil
    }
    func find(_ type: String, _ id: String?) -> Resource? {
        guard let id else { return nil }
        return (data + included).first { $0.type == type && $0.id == id }
    }
    func user(for resource: Resource, relation: String = "user") -> Resource? {
        find("users", resource.related(relation).first)
    }
}

struct Topic: Identifiable, Codable, Equatable {
    var resource: Resource
    var author: Resource?
    var tags: [Resource]
    var preview: TopicPreview?
    var id: String { resource.id }
    var title: String { resource.text("title") }
    var url: URL { ForumNetwork.shared.current.site.home.appendingPathComponent("d/\(id)") }
    init(_ r: Resource, in document: Document) {
        resource = r; author = document.user(for: r)
        tags = r.related("tags").compactMap { document.find("tags", $0) }
        if let first = document.find("posts", r.related("firstPost").first), !first.flag("isHidden") {
            preview = TopicPreview(html: first.text("contentHtml"))
        }
    }
}

struct ForumPost: Identifiable {
    let content: ReplyContent
    var resource: Resource
    var author: Resource?
    var polls: [ForumPoll]
    var discussion: Resource?
    var id: String { resource.id }
    init(_ r: Resource, in document: Document) {
        resource = r; author = document.user(for: r)
        content = ReplyContent(html: r.text("contentHtml"), document: document)
        discussion = document.find("discussions", r.related("discussion").first)
        polls = r.related("polls").compactMap { document.find("polls", $0) }.map { ForumPoll($0, in: document) }
    }
}

struct LoginSession: Codable, Equatable {
    let token: String
    let userId: Int
}

enum ForumError: LocalizedError {
    case message(String), unauthorized
    var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .unauthorized: return "登录已失效，请重新登录。草稿会保留。"
        }
    }
}

extension Resource {
    var displayName: String { text("displayName").isEmpty ? text("username") : text("displayName") }
    func isLiked(by userID: Int?) -> Bool {
        guard let userID else { return false }
        return related("likes").contains(String(userID))
    }
    func tagTitle(in tags: [Resource]) -> String {
        if let parentID = related("parent").first, let parent = tags.first(where: { $0.id == parentID }) { return parent.text("name") + " / " + text("name") }
        return text("name")
    }
}

func forumDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter.date(from: value)
}
