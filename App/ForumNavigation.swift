import SwiftUI

// Keep the navigation history independent of the presence and order of List rows.
struct PageResource: Hashable {
    let value: Resource
    init(_ value: Resource) { self.value = value }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.type == rhs.value.type && lhs.value.id == rhs.value.id
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(value.type)
        hasher.combine(value.id)
    }
}

enum ForumPage: Hashable {
    case search, settings, bookmarks, history, following, network, reading, account, videos
    case board(PageResource), boardSearch(PageResource), query(String), username(String)
    case member(PageResource)
    case topic(String, number: Int? = nil, post: String? = nil)
    case reply(String, author: String, discussion: String)

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .search: SearchView()
        case .query(let text): SearchView(query: text)
        case .boardSearch(let tag): SearchView(tag: tag.value)
        case .username(let slug): LinkedMember(slug: slug)
        case .settings: SettingsView()
        case .bookmarks: BookmarksView()
        case .history: ReadingHistoryView()
        case .following: FollowingView()
        case .network: NetworkSettingsView()
        case .videos: VideoLibraryView()
        case .reading: ReadingSettingsView()
        case .account: AccountEditorView()
        case .board(let tag): DiscussionListView(tag: tag.value)
        case .member(let member): MemberProfileView(member: member.value)
        case .topic(let id, let number, let post): TopicDetailView(id: id, initialNumber: number, initialPostID: post)
        case .reply(let id, let author, let discussion): MemberPostView(postID: id, authorID: author, discussionID: discussion)
        }
    }
}

final class ForumNavigation: ObservableObject {
    @Published var path: [ForumPage] = []
    func push(_ page: ForumPage) { path.append(page) }
}

struct ForumStack<Root: View>: View {
    @StateObject private var navigation = ForumNavigation()
    @EnvironmentObject private var store: AppStore
    @ViewBuilder let root: () -> Root
    var body: some View {
        NavigationStack(path: $navigation.path) {
            root().navigationDestination(for: ForumPage.self) { $0.destination }
        }.environmentObject(navigation)
            .environment(\.openURL, OpenURLAction { url in
                guard let page = ForumLink.page(url, tags: store.tags) else { return .systemAction }
                if navigation.path.last != page { navigation.push(page) }
                return .handled
            })
    }
}

private struct LinkedMember: View {
    let slug: String
    @EnvironmentObject private var store: AppStore
    @State private var user: Resource?
    @State private var error: String?

    var body: some View {
        Group {
            if let user { MemberProfileView(member: user) }
            else if let error { InlineError(message: error) { Task { await load() } } }
            else { ProgressView("正在加载资料…") }
        }.loadOnce(id: store.accountRevision) { await load() }
    }
    private func load() async {
        let session = store.session
        user = nil; error = nil
        do {
            let doc = try await store.api.document("users/" + slug, query: [.init(name: "bySlug", value: "1")], token: session?.token)
            guard !Task.isCancelled, session == store.session else { return }
            guard let account = doc.data.first, account.type == "users", !account.id.isEmpty else {
                throw ForumError.message("找不到这位成员。")
            }
            user = account
        } catch { if !Task.isCancelled && session == store.session { self.error = error.localizedDescription } }
    }
}

// SwiftUI restarts .task when a covered page becomes visible again.
private struct InitialLoad<Key: Equatable>: ViewModifier {
    let key: Key
    let action: () async -> Void
    @State private var completed: Key?
    func body(content: Content) -> some View {
        content.task(id: key) {
            guard completed != key else { return }
            completed = nil
            await action()
            if !Task.isCancelled { completed = key }
        }
    }
}

extension View {
    func loadOnce<Key: Equatable>(id: Key, perform: @escaping () async -> Void) -> some View {
        modifier(InitialLoad(key: id, action: perform))
    }
    func refreshReading(_ action: @escaping @Sendable () async -> Void) -> some View {
        refreshable { await ReadingCache.$forceNetwork.withValue(true) { await action() } }
    }
}

// A stable last row stays mounted during the request. Changing the cursor
// starts another page only while that row is still visible.
struct PageTrigger: View {
    let cursor: Int
    let load: () async -> Void
    var body: some View {
        ProgressView().accessibilityLabel("正在加载更多")
            .frame(maxWidth: .infinity, minHeight: 46)
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
            .task(id: cursor) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                await load()
            }
    }
}
