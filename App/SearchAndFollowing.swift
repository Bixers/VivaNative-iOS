import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var results = SearchResults()
    @State private var query: String
    @State private var scope = SearchScope.all
    @State private var sort = SearchOrder.relevance
    @FocusState private var editing: Bool
    var tag: Resource?
    init(query: String = "", tag: Resource? = nil) {
        _query = State(initialValue: query)
        self.tag = tag
    }
    private var request: ForumSearch {
        ForumSearch(term: query.trimmingCharacters(in: .whitespacesAndNewlines), scope: scope, sort: sort, tag: tag?.text("slug"))
    }
    private struct Key: Equatable { let search: ForumSearch; let revision: Int }
    var body: some View {
        List {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                    TextField("搜索标题、正文和回复", text: $query)
                        .submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($editing).onSubmit { editing = false }.accessibilityIdentifier("forum-search")
                    if !query.isEmpty {
                        Button { query = ""; editing = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondaryText)
                        }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, 14).frame(minHeight: 46)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 13))
                Picker("搜索范围", selection: $scope) {
                    ForEach(SearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    Text(scope == .content ? "正文与回复" : scope == .title ? "标题匹配" : "全部结果")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Menu {
                        ForEach(request.orders, id: \.self) { choice in
                            Button { sort = choice } label: {
                                if choice == request.effectiveOrder { Label(choice.rawValue, systemImage: "checkmark") }
                                else { Text(choice.rawValue) }
                            }
                        }
                    } label: {
                        Label(request.effectiveOrder.rawValue, systemImage: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }.buttonStyle(.borderless).accessibilityIdentifier("search-order")
                }
            }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            ForEach(results.hits) { hit in
                NavigationLink(value: hit.destination) { SearchResultRow(hit: hit, term: request.term) }
                    .listRowBackground(Theme.canvas)
            }
            if let error = results.error {
                InlineError(message: error) { Task { await load(results.next == nil) } }
            } else if let cursor = results.next {
                PageTrigger(cursor: cursor) { await load(false) }
            } else if results.loading {
                ProgressView("正在搜索…").frame(maxWidth: .infinity).padding()
            } else if !request.term.isEmpty && results.hits.isEmpty {
                ContentUnavailableView("没有找到结果", systemImage: "magnifyingglass", description: Text("换个关键词或搜索范围试试"))
            }
        }.listStyle(.plain).communityPage().navigationTitle(tag.map { "搜索 · " + $0.text("name") } ?? "搜索")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.immediately)
            .loadOnce(id: Key(search: request, revision: store.accountRevision)) { await load(true, debounce: true) }
            .refreshReading { await load(true) }
    }
    private func load(_ reset: Bool, debounce: Bool = false) async {
        await results.load(request, api: store.api, token: store.token, reset: reset, debounce: debounce)
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit
    let term: String
    private func highlighted(_ text: String) -> Text {
        guard !term.isEmpty, let range = text.range(of: term, options: .caseInsensitive) else { return Text(text) }
        var value = AttributedString(text)
        if let match = value.range(of: String(text[range])) {
            value[match].foregroundColor = Theme.tint
            value[match].backgroundColor = Theme.tint.opacity(0.12)
        }
        return Text(value)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if hit.kind == .content {
                    Label(hit.number.map { "内容 · 第 \($0) 楼" } ?? "内容", systemImage: "text.bubble")
                } else {
                    Label(hit.kind == .title ? "标题" : "相关讨论", systemImage: "textformat")
                }
                Spacer()
                if let date = hit.date { Text(date, style: .date).foregroundStyle(Theme.secondaryText) }
            }.font(.caption.weight(.semibold)).foregroundStyle(Theme.tint)
            highlighted(hit.topic.text("title")).font(.headline).lineLimit(2)
            if !hit.excerpt.isEmpty {
                highlighted(hit.excerpt).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(3)
            }
            HStack {
                if !hit.author.isEmpty { Text(hit.author).lineLimit(1) }
                Spacer()
                Text("\(max(0, hit.topic.count("commentCount") - 1)) 条回复")
            }.font(.caption).foregroundStyle(Theme.secondaryText)
        }.padding(.vertical, 10)
    }
}

struct FollowingView: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var feed = FeedModel()
    var body: some View {
        List {
            if let error = feed.error { InlineError(message: error) { Task { await load(!feed.hasNext) } } }
            ForEach(feed.topics) { topic in NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) }.listRowBackground(Theme.canvas) }
            if feed.loading && !feed.hasNext { ProgressView() }
            if !feed.loading && feed.topics.isEmpty && feed.error == nil { ContentUnavailableView("还没有关注的讨论", systemImage: "bell", description: Text("在讨论详情中点按关注，后续更新会出现在这里。")) }
            if feed.hasNext && feed.error == nil { PageTrigger(cursor: feed.offset) { await load(false) } }
        }.listStyle(.plain).communityPage().navigationTitle("关注的讨论").navigationBarTitleDisplayMode(.inline)
            .loadOnce(id: store.accountRevision) { await load(true) }.refreshReading { await load(true) }
    }
    private func load(_ reset: Bool) async {
        guard store.session != nil else { feed.clear(); return }
        await feed.load(api: store.api, token: store.token, query: "", tag: nil, sort: "-lastPostedAt", reset: reset, subscription: "follow")
    }
}
