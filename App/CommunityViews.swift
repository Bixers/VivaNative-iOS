import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @State private var createdID: String?
    var body: some View {
        TabView(selection: $store.selectedTab) {
            ForumStack { DiscussionListView() }.tag(0)
            ForumStack { TagsView() }.tag(1)
            ForumStack { NotificationsView() }.tag(2)
            ForumStack { AccountView() }.id(store.owner).tag(3)
        }
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $store.showLogin) { LoginView() }
        .onChange(of: store.showLogin) { _, showing in
            if !showing && store.composeAfterLogin {
                store.composeAfterLogin = false
                if store.session != nil { store.showComposer = true }
            }
        }
        .sheet(isPresented: $store.showComposer, onDismiss: {
            if let id = createdID { store.pendingTopicID = id; store.pendingPostNumber = nil; createdID = nil }
        }) { ComposerView(discussion: nil, initialTagID: nil) { id, _ in createdID = id; store.feedRevision += 1 } }
        .sheet(item: Binding(get: { store.pendingTopicID.map(TopicDestination.init) }, set: { store.pendingTopicID = $0?.id; if $0 == nil { store.pendingPostNumber = nil } })) { destination in
            ForumStack { TopicDetailView(id: destination.id, initialNumber: store.pendingPostNumber).toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { store.pendingTopicID = nil } } } }
        }
    }
}

struct TopicDestination: Identifiable, Hashable { let id: String }

@MainActor
final class FeedModel: ObservableObject {
    @Published var topics: [Topic] = []
    @Published var loading = false
    @Published var error: String?
    @Published var hasNext = false
    private(set) var offset = 0
    private var generation = UUID()
    func clear() { generation = UUID(); offset = 0; topics = []; hasNext = false; loading = false; error = nil }
    func load(api: ForumAPI, token: String?, query: String, tag: String?, sort: String, reset: Bool, author: Resource? = nil, subscription: String? = nil) async {
        if !reset && (loading || !hasNext) { return }
        if reset { generation = UUID(); offset = 0; topics = []; hasNext = false }
        let requestID = generation
        loading = true; error = nil
        do {
            let doc = try await api.discussions(query: query, tag: tag, sort: sort, offset: offset, token: token, author: author, subscription: subscription)
            try Task.checkCancellation()
            guard generation == requestID else { return }
            let next = doc.data.map { Topic($0, in: doc) }
            var existing = Set(topics.map(\.id))
            let fresh = next.filter { existing.insert($0.id).inserted }
            topics.append(contentsOf: fresh)
            let following = doc.followingOffset(after: offset)
            hasNext = following != nil && !fresh.isEmpty
            if let following { offset = following }
        } catch is CancellationError { }
        catch { if generation == requestID && !Task.isCancelled { self.error = error.localizedDescription } }
        if generation == requestID { loading = false }
    }
}

struct DiscussionListView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var store: AppStore
    @StateObject private var model = FeedModel()
    var tag: Resource? = nil
    @EnvironmentObject private var navigation: ForumNavigation
    @State private var sort = "-lastPostedAt"
    @State private var composing = false
    @State private var composeAfterLogin = false
    @State private var loadedTaskID = ""
    @State private var createdID: String?
    private var taskID: String { "\(store.accountRevision)|\(store.feedRevision)|\(sort)|\(tag?.id ?? "all")" }
    var body: some View {
        List {
            if tag == nil {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        CommunityHeader(title: "生如夏花", subtitle: "每一次相遇，都值得认真回应")
                        Button { navigation.push(.search) } label: { Image(systemName: "magnifyingglass").font(.title3).frame(width: 44, height: 44).background(Theme.surface, in: Circle()) }
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityLabel("搜索讨论").padding(.top, verticalSizeClass == .compact ? 0 : 16)
                        Button { store.selectedTab = 2 } label: { Image(systemName: "bell").font(.title3).frame(width: 44, height: 44) }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityLabel("通知").padding(.top, verticalSizeClass == .compact ? 0 : 16)
                    }
                    if verticalSizeClass == .compact {
                        HStack {
                            Picker("讨论排序", selection: $sort) {
                                Text("最新").tag("-lastPostedAt"); Text("热门").tag("-commentCount")
                                Text("新帖").tag("-createdAt"); Text("推荐").tag("front")
                            }.pickerStyle(.menu).accessibilityIdentifier("compact-sort").frame(minHeight: 44)
                            Spacer(); allBoards
                        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.bottom, 4)
                    } else if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            ScrollView(.horizontal, showsIndicators: false) { sortChoices }
                            allBoards
                        }.padding(.bottom, 12)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { sortChoices; allBoards } }.padding(.bottom, 12)
                    }
                }.buttonStyle(.plain).listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            } else if let tag {
                NavigationLink(value: ForumPage.boardSearch(PageResource(tag))) {
                    Label("搜索板块内讨论", systemImage: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            }
            if let error = model.error {
                InlineError(message: error) { Task { await reload(reset: model.topics.isEmpty) } }
                if tag == nil {
                    NavigationLink(value: ForumPage.network) { Label("网络设置", systemImage: "network") }
                }
            }
            if model.loading && model.topics.isEmpty { ProgressView("正在加载讨论…").frame(maxWidth: .infinity).padding(32) }
            if !model.loading && model.topics.isEmpty && model.error == nil {
                ContentUnavailableView("这里还没有讨论", systemImage: "text.bubble", description: Text("下拉刷新，或发布第一个话题。"))
            }
            ForEach(model.topics) { topic in
                NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) }
                    .swipeActions(edge: .trailing) {
                        Button { store.toggleBookmark(topic) } label: { Label(store.bookmarks.contains(where: { $0.id == topic.id }) ? "取消收藏" : "收藏", systemImage: "bookmark") }.tint(Theme.tint)
                    }
                    .listRowBackground(Theme.canvas)
            }
            if model.hasNext && model.error == nil {
                PageTrigger(cursor: model.offset) { await reload(reset: false) }
            }
        }
        .listStyle(.plain)
        .listRowSpacing(0)
        .environment(\.defaultMinListRowHeight, 0)
        .communityPage(root: tag == nil)
        .navigationTitle(tag?.text("name") ?? "生如夏花")


        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if tag != nil { Button {
                    if store.session == nil { composeAfterLogin = true; store.showLogin = true }
                    else { composing = true }
                } label: { Label("发布讨论", systemImage: "square.and.pencil") }
                .accessibilityIdentifier("compose") }
            }
        }
        .task(id: taskID) {
            if loadedTaskID == taskID && !model.topics.isEmpty { return }
            await reload(reset: true)
            if !Task.isCancelled { loadedTaskID = taskID }
        }
        .refreshReading { await store.refreshForum(); await reload(reset: true) }
        .onChange(of: store.showLogin) { _, showing in
            if !showing && composeAfterLogin && store.session != nil { composing = true }
            if !showing { composeAfterLogin = false }
        }
        .sheet(isPresented: $composing, onDismiss: {
            if let id = createdID { navigation.push(.topic(id)); createdID = nil }
        }) {
            ComposerView(discussion: nil, initialTagID: tag?.id) { newID, _ in
                createdID = newID
                Task { await reload(reset: true) }
            }
        }
    }
    private var sortChoices: some View {
        HStack(spacing: 4) { sortButton("最新", value: "-lastPostedAt"); sortButton("热门", value: "-commentCount"); sortButton("新帖", value: "-createdAt"); sortButton("推荐", value: "front") }
    }
    private var allBoards: some View {
        Button { store.selectedTab = 1 } label: {
            HStack(spacing: 3) { Text("全部板块"); Image(systemName: "chevron.right").font(.caption2) }.font(.caption).fixedSize(horizontal: true, vertical: false).frame(minHeight: 44)
        }.foregroundStyle(Theme.secondaryText)
    }
    private func sortButton(_ title: String, value: String) -> some View {
        Button { sort = value } label: {
            Text(title).font(.subheadline.weight(sort == value ? .semibold : .regular)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .foregroundStyle(sort == value ? Theme.tint : Theme.secondaryText)
                .background(sort == value ? Theme.tint.opacity(0.12) : .clear, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(sort == value ? [.isSelected] : [])
    }
    private func reload(reset: Bool) async {
        await model.load(api: store.api, token: store.token, query: "", tag: tag?.text("slug"), sort: sort, reset: reset)
    }
}

struct TopicRow: View {
    let topic: Topic
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.board(topic.tags.first)).frame(width: 3)
            VStack(alignment: .leading, spacing: 12) {
                if !topic.tags.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { ForEach(topic.tags.prefix(2)) { BoardChip(tag: $0) } }
                        VStack(alignment: .leading, spacing: 5) { ForEach(topic.tags.prefix(2)) { BoardChip(tag: $0) } }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if topic.resource.flag("isSticky") || topic.resource.flag("isStickiest") { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.tint).accessibilityLabel("置顶") }
                    if topic.resource.flag("isLocked") { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Theme.secondaryText).accessibilityLabel("已锁定") }
                    Text(topic.title).font(.headline).foregroundStyle(.primary).lineLimit(typeSize.isAccessibilitySize ? nil : 3).fixedSize(horizontal: false, vertical: true)
                }
                if let preview = topic.preview {
                    if !preview.excerpt.isEmpty { Text(preview.excerpt).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(typeSize.isAccessibilitySize ? 3 : 2) }
                    if !preview.images.isEmpty || preview.videos > 0 || preview.files > 0 {
                        HStack(spacing: 8) {
                            ForEach(preview.images, id: \.self) { CommunityThumbnail(url: $0).frame(maxWidth: .infinity).frame(height: 84) }
                            if preview.videos > 0 || preview.files > 0 {
                                VStack(alignment: .leading, spacing: 9) {
                                    Image(systemName: preview.videos > 0 ? "video" : "paperclip").font(.title3)
                                    Text(preview.videos > 0 ? "\(preview.videos) 段视频" : "\(preview.files) 个附件").font(.caption)
                                }.foregroundStyle(Theme.tint).frame(maxWidth: .infinity, minHeight: 84).background(Theme.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { author; date; Spacer(minLength: 0); replies }
                    VStack(alignment: .leading, spacing: 8) { author; date; replies }
                }.font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }.padding(.vertical, 18).fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 16 }
    }
    private var author: some View { HStack(spacing: 7) { AvatarView(user: topic.author, size: 25); Text(topic.author?.displayName ?? "社区成员").fontWeight(.medium).lineLimit(1) } }
    @ViewBuilder private var date: some View { if let date = forumDate(topic.resource.text("lastPostedAt")) { Text(date, style: .relative).lineLimit(1) } }
    private var replies: some View { Label("\(max(0, topic.resource.count("commentCount") - 1))", systemImage: "bubble.right").accessibilityLabel("\(max(0, topic.resource.count("commentCount") - 1)) 条回复") }
}

struct TagsView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    @EnvironmentObject private var store: AppStore
    @State private var search = ""
    private var visible: [Resource] { store.tags.filter { search.isEmpty || $0.text("name").localizedCaseInsensitiveContains(search) || $0.text("description").localizedCaseInsensitiveContains(search) } }
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) { CommunityHeader(title: "发现", subtitle: "沿着标签，找到同频的话题"); Button { navigation.push(.search) } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel("搜索论坛").padding(.top, 16) }
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText); TextField("搜索板块", text: $search) }.padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14)).padding(.bottom, 16)
            }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            if let error = store.lastError { InlineError(message: error) { Task { await store.refreshForum() } } }
            ForEach(visible) { tag in
                NavigationLink(value: ForumPage.board(PageResource(tag))) {
                    HStack(alignment: .top, spacing: 14) {
                        Text(String(tag.text("name").prefix(1))).font(.title2.weight(.semibold)).foregroundStyle(Theme.tint)
                            .frame(width: 52, height: 52).background(Theme.board(tag).opacity(0.13), in: RoundedRectangle(cornerRadius: 15))
                        VStack(alignment: .leading, spacing: 7) {
                            Text(tag.tagTitle(in: store.tags)).font(.headline).foregroundStyle(.primary)
                            if !tag.text("description").isEmpty { Text(tag.text("description")).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                            Text("\(tag.count("discussionCount")) 个讨论").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }.padding(.vertical, 14)
                }.listRowBackground(Theme.canvas)
            }
            if visible.isEmpty && store.lastError == nil { ContentUnavailableView("没有找到板块", systemImage: "square.grid.2x2", description: Text("试试其他关键词，或下拉刷新。")) }
        }.listStyle(.plain).communityPage(root: true)
            .refreshReading { await store.refreshForum() }
    }
}

struct BookmarksView: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        List {
            if store.bookmarks.isEmpty { ContentUnavailableView("把喜欢的讨论留在这里", systemImage: "bookmark", description: Text("在讨论列表左滑，或点按详情页的收藏按钮。收藏保存在本机，并按账号分开。")) }
            ForEach(store.bookmarks) { topic in
                NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) }
                    .swipeActions { Button("移除", role: .destructive) { store.toggleBookmark(topic) } }.listRowBackground(Theme.canvas)
            }
        }.listStyle(.plain).communityPage().navigationTitle("收藏")

    }
}

struct InlineError: View {
    let message: String
    var retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("暂时无法完成", systemImage: "exclamationmark.circle").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).textSelection(.enabled)
            Button("重试", action: retry).buttonStyle(.bordered).frame(minHeight: 44)
        }.padding(.vertical, 12).accessibilityElement(children: .contain)
    }
}

struct AvatarView: View {
    let user: Resource?
    var size: CGFloat = 36
    var body: some View {
        ForumImage(url: NativeHTML.safeURL(user?.text("avatarUrl") ?? "")) { phase in
            if case .success(let image) = phase { image.resizable().scaledToFill() }
            else { Text(String((user?.displayName ?? "夏").prefix(1))).font(.headline).foregroundStyle(Theme.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.tint.opacity(0.12)) }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}
