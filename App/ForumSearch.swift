import Foundation
import Combine
import SwiftSoup

enum SearchScope: String, CaseIterable {
    case all = "全部", title = "标题", content = "内容"
}

enum SearchOrder: String, CaseIterable {
    case relevance = "相关性", latest = "最新回复", top = "回复最多", newest = "最新发布", oldest = "最早发布", az = "标题升序", za = "标题降序"
    var field: String? {
        switch self {
        case .relevance: return nil
        case .latest: return "-lastPostedAt"
        case .top: return "-commentCount"
        case .newest: return "-createdAt"
        case .oldest: return "createdAt"
        case .az: return "title"
        case .za: return "-title"
        }
    }
}

struct SearchHit: Identifiable {
    enum Kind: Equatable { case title, content, related }
    let kind: Kind
    let topic: Resource
    let excerpt: String
    let author: String
    let number: Int?
    let postID: String?
    let date: Date?
    var id: String { postID.map { "post-\($0)" } ?? "topic-\(topic.id)" }
    var destination: ForumPage { .topic(topic.id, number: number, post: postID) }
}

struct ForumSearch: Equatable {
    let term: String
    var scope: SearchScope = .all
    var sort: SearchOrder = .relevance
    var tag: String? = nil

    // Forum post search returns individual replies. Board constraints and
    // discussion-level ordering use the site's mostRelevantPost relationship.
    var usesPosts: Bool { scope == .content && tag == nil }
    var orders: [SearchOrder] { usesPosts ? [.relevance, .newest, .oldest] : SearchOrder.allCases }
    var effectiveOrder: SearchOrder { orders.contains(sort) ? sort : .relevance }

    func parameters(offset: Int) -> [URLQueryItem] {
        var params: [URLQueryItem] = [
            .init(name: "filter[q]", value: term),
            .init(name: "page[limit]", value: "20"),
            .init(name: "page[offset]", value: String(offset)),
            .init(name: "include", value: usesPosts ? "discussion,user" : "user,tags,mostRelevantPost,mostRelevantPost.user")
        ]
        if let field = effectiveOrder.field { params.append(.init(name: "sort", value: field)) }
        if let tag { params.append(.init(name: "filter[tag]", value: tag)) }
        if usesPosts { params.append(.init(name: "filter[type]", value: "comment")) }
        return params
    }

    func results(in doc: Document) -> [SearchHit] {
        let words = term.split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ text: String) -> Bool {
            !words.isEmpty && words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
        var hits = [SearchHit]()
        for item in doc.data where !item.flag("isHidden") {
            let topic: Resource
            let post: Resource?
            if usesPosts {
                guard item.type == "posts", let parent = doc.find("discussions", item.related("discussion").first) else { continue }
                topic = parent
                post = item
            } else {
                guard item.type == "discussions" else { continue }
                topic = item
                post = doc.find("posts", item.related("mostRelevantPost").first)
            }
            guard !topic.flag("isHidden") else { continue }
            let titleHit = matches(topic.text("title"))
            if scope != .content && (titleHit || (scope == .all && post == nil)) {
                hits.append(SearchHit(kind: titleHit ? .title : .related, topic: topic, excerpt: "",
                    author: doc.user(for: topic)?.displayName ?? "", number: nil, postID: nil,
                    date: forumDate(topic.text(effectiveOrder == .latest ? "lastPostedAt" : "createdAt"))))
            }
            guard scope != .title, let post, !post.flag("isHidden"),
                  post.related("discussion").first.map({ $0 == topic.id }) ?? true else { continue }
            var text = post.text("contentPlain")
            if text.isEmpty, let body = try? SwiftSoup.parseBodyFragment(post.text("contentHtml")).body() {
                _ = try? body.select("details,.spoiler,script,style").remove()
                text = (try? body.text()) ?? ""
            }
            if !usesPosts && titleHit && !matches(text) { continue }
            let match = text.range(of: term, options: .caseInsensitive) ?? words.compactMap { text.range(of: $0, options: .caseInsensitive) }.first
            let start = match.flatMap { text.index($0.lowerBound, offsetBy: -30, limitedBy: text.startIndex) } ?? text.startIndex
            let excerpt = (start == text.startIndex ? "" : "…") + String(text[start...].prefix(180))
            let number = post.count("number")
            hits.append(SearchHit(kind: .content, topic: topic, excerpt: excerpt,
                author: doc.user(for: post)?.displayName ?? "", number: number > 0 ? number : nil,
                postID: post.id, date: forumDate(post.text("createdAt"))))
        }
        return hits
    }
}

extension ForumAPI {
    func search(_ request: ForumSearch, offset: Int, token: String?) async throws -> Document {
        try await document(request.usesPosts ? "posts" : "discussions", query: request.parameters(offset: offset), token: token)
    }
}

@MainActor
final class SearchResults: ObservableObject {
    @Published private(set) var hits = [SearchHit]()
    @Published private(set) var next: Int?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private var generation = UUID()
    private var seen = Set<String>()
    private var cursor = 0

    func load(_ request: ForumSearch, api: ForumAPI, token: String?, reset: Bool, debounce: Bool = false) async {
        if reset {
            generation = UUID()
            cursor = 0; seen = []; hits = []; next = nil
        } else if loading || next == nil { return }
        let current = generation
        error = nil
        loading = !request.term.isEmpty
        guard loading else { return }
        defer { if current == generation { loading = false } }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(350)) }
            let doc = try await api.search(request, offset: cursor, token: token)
            try Task.checkCancellation()
            guard current == generation else { return }
            var added = false
            for item in doc.data where seen.insert(item.id).inserted { added = true }
            var ids = Set(hits.map(\.id))
            hits += request.results(in: doc).filter { ids.insert($0.id).inserted }
            next = added ? doc.followingOffset(after: cursor) : nil
            if let next { cursor = next }
        } catch {
            if current == generation && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
