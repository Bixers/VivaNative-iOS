import SwiftUI

struct TopicDetailView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    let id: String
    var initialNumber: Int? = nil
    var initialPostID: String? = nil
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var topic: Topic?
    @State private var posts: [ForumPost] = []
    @State private var offset = 0
    @State private var hasNext = false
    @State private var previousOffset: Int?
    @State private var loadingEarlier = false
    @State private var previousError: String?
    @State private var highlightedID: String?
    @State private var loading = false
    @State private var error: String?
    @State private var actionError: String?
    @State private var busy = false
    @State private var composing = false
    @State private var replyAfterLogin = false
    @State private var editingPost: ForumPost?
    @State private var composerTopic: Topic?
    @State private var initialContent = ""
    @State private var scrollPostID: String?
    @State private var jump = false
    @State private var floor = ""
    @State private var jumping = false
    @State private var jumpTask: Task<Void, Never>?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var deletion: Deletion?
    @State private var generation = UUID()
    @State private var lastVisibleNumber = 0
    private struct Deletion: Identifiable { let type: String; let id: String }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if let topic {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            ViewThatFits(in: .horizontal) { HStack { ForEach(topic.tags) { tag in Button { navigation.push(.board(PageResource(tag))) } label: { BoardChip(tag: tag) }.buttonStyle(.plain) } }; VStack(alignment: .leading) { ForEach(topic.tags) { tag in Button { navigation.push(.board(PageResource(tag))) } label: { BoardChip(tag: tag) }.buttonStyle(.plain) } } }
                            Text(topic.title).font(.title.bold()).textSelection(.enabled)
                            HStack {
                                Label("\(topic.resource.count("commentCount")) 条内容", systemImage: "text.bubble")
                                if topic.resource.flag("isLocked") { Label("已锁定", systemImage: "lock") }
                                if topic.resource.flag("isHidden") { Label("已隐藏", systemImage: "eye.slash") }
                            }.font(.caption).foregroundStyle(Theme.secondaryText)
                        }.padding(.vertical, 12)
                    }.listRowBackground(Theme.canvas)
                }
                if let error { InlineError(message: error) { Task { await load(reset: posts.isEmpty) } } }
                if let previousError {
                    InlineError(message: previousError) { Task { await earlier(proxy) } }
                } else if let previousOffset, !jumping && scrollPostID == nil {
                    PageTrigger(cursor: previousOffset) { await earlier(proxy) }
                }
                ForEach(posts) { post in
                    Section { postBody(post).id(post.id) }
                        .listRowBackground(highlightedID == post.id ? Theme.brandSoft : Theme.surface)
                        .onAppear { lastVisibleNumber = max(lastVisibleNumber, post.resource.count("number")) }
                }
                if loading && !hasNext { ProgressView("正在加载内容…").frame(maxWidth: .infinity).padding() }
                if hasNext && error == nil && !jumping && scrollPostID == nil {
                    PageTrigger(cursor: offset) { await load(reset: false) }
                }
                if !loading && posts.isEmpty && error == nil { ContentUnavailableView("暂时没有内容", systemImage: "text.bubble") }
            }
            .listStyle(.insetGrouped).listSectionSpacing(12).communityPage().navigationTitle("讨论").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItemGroup(placement: .primaryAction) { topicToolbar } }
            .safeAreaInset(edge: .bottom) { replyBar }
            .sheet(isPresented: $jump) { floorPicker }
            .loadOnce(id: store.accountRevision) {
                await load(reset: true, near: initialNumber)
                guard !Task.isCancelled, error == nil else { return }
                if let initialNumber { await locate(number: initialNumber) }
                else if let initialPostID {
                    do {
                        let doc = try await store.api.document("posts/\(initialPostID)", token: store.token)
                        guard let resource = doc.data.first, resource.related("discussion") == [id] else { throw ForumError.message("通知所指的回复已无法查看。") }
                        await locate(number: resource.count("number"))
                    } catch { actionError = error.localizedDescription }
                }
            }
            .refreshReading {
                guard !jumping else { return }
                let target = posts.first(where: { $0.id == highlightedID })?.resource.count("number")
                await load(reset: true, near: target)
                if let target, error == nil { await locate(number: target) }
            }
            .sheet(isPresented: $composing, onDismiss: { if let scrollPostID { proxy.scrollTo(scrollPostID, anchor: .center) } }) {
                if let target = composerTopic ?? topic {
                    ComposerView(discussion: target, initialTagID: nil, completion: { _, post in
                        if let post { posts.removeAll { $0.id == post.id }; posts.append(post); posts.sort { $0.resource.count("number") < $1.resource.count("number") }; scrollPostID = post.id }
                    }, initialContent: initialContent, editingPost: editingPost)
                }
            }
            .task(id: scrollPostID) {
                guard let target = scrollPostID else { return }
                // A notification may resolve before the push animation and
                // before the preceding HTML rows expand to their final height.
                await Task.yield()
                guard !Task.isCancelled else { return }
                highlightedID = target
                proxy.scrollTo(target, anchor: .top)
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard target == scrollPostID else { return }
                proxy.scrollTo(target, anchor: .top)
                scrollPostID = nil
            }
            .onChange(of: jump) { _, showing in if !showing { jumpTask?.cancel(); if let scrollPostID { proxy.scrollTo(scrollPostID, anchor: .top) } } }
            .onChange(of: store.showLogin) { _, showing in if !showing && replyAfterLogin { replyAfterLogin = false; if store.session != nil { composing = true } } }
            .alert("操作未完成", isPresented: Binding(get: { actionError != nil && !jump }, set: { if !$0 { actionError = nil } })) { Button("好") { actionError = nil } } message: { Text(actionError ?? "") }
            .alert("修改标题", isPresented: $renaming) {
                TextField("讨论标题", text: $newTitle)
                Button("取消", role: .cancel) {}
                Button("保存") { Task { await changeTopic(["title": newTitle]) } }
            }
            .confirmationDialog("永久删除后无法恢复，确定继续？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), titleVisibility: .visible) {
                if let target = deletion { Button("永久删除", role: .destructive) { Task { await delete(target) } } }
            }
            .onDisappear { jumpTask?.cancel(); markRead() }
        }
    }

    private var floorPicker: some View {
        NavigationStack {
            List {
                Section("跳转到楼层") {
                    TextField("例如 12", text: $floor).keyboardType(.numberPad).accessibilityIdentifier("floor-number")
                    Button(jumping ? "正在加载目标楼层…" : "跳转") {
                        guard let number = Int(floor), number > 0 else { return }
                        jumpTask = Task { await locate(number: number) }
                    }.disabled(jumping || (Int(floor) ?? 0) <= 0).accessibilityIdentifier("floor-jump")
                    if jumping { ProgressView("已读取 \(posts.count) 条内容") }
                    if let actionError { Text(actionError).foregroundStyle(Theme.errorText) }
                }
                Section("已加载楼层") { ForEach(posts) { post in Button("第 \(post.resource.count("number")) 楼 · \(post.author?.displayName ?? "社区成员")") { scrollPostID = post.id; jump = false }.frame(minHeight: 44) } }
            }.communityPage().navigationTitle("楼层").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { jumpTask?.cancel(); jump = false } } }
        }.presentationDetents([.medium, .large])
    }
    private func postBody(_ post: ForumPost) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PostIdentity(post: post, ownerID: topic?.resource.related("user").first)
            if post.resource.flag("isHidden") { Label("这条内容已隐藏", systemImage: "eye.slash").foregroundStyle(Theme.secondaryText) }
            else if post.resource.text("contentType") == "comment" {
                ReplyContextLine(post: post) { target in
                    guard let number = target.number else { return }
                    if let discussion = target.discussion, discussion != id {
                        navigation.push(.topic(discussion, number: number))
                    } else {
                        jumpTask?.cancel()
                        scrollPostID = nil
                        jumpTask = Task { await Task.yield(); await locate(number: number) }
                    }
                }
                NativePostContent(html: post.content.body).environment(\.forumPostID, post.id)
                ForEach(post.polls) { poll in PollCard(poll: poll) { await refreshPost(post.id) } }
            } else { Label("讨论状态已更新", systemImage: "info.circle").font(.subheadline).foregroundStyle(Theme.secondaryText) }
            if post.resource.attributes["isApproved"] == .bool(false) { Label("等待审核", systemImage: "clock").font(.caption).foregroundStyle(Theme.secondaryText) }
            postActions(post)
        }.padding(.vertical, 3)
    }
    private func postActions(_ post: ForumPost) -> some View {
        HStack(spacing: 20) {
            if post.resource.flag("canLike") && !post.resource.flag("isHidden") {
                Button { Task { await changePost(post, ["isLiked": !post.resource.isLiked(by: store.session?.userId)]) } } label: { Label("\(post.resource.count("likesCount"))", systemImage: post.resource.isLiked(by: store.session?.userId) ? "hand.thumbsup.fill" : "hand.thumbsup").frame(minHeight: 44) }
                    .accessibilityLabel(post.resource.isLiked(by: store.session?.userId) ? "取消点赞" : "点赞")
            }
            if post.resource.text("contentType") == "comment" && !post.resource.flag("isHidden") {
                Button { compose(quote: post) } label: { Label("回复", systemImage: "arrowshape.turn.up.left").frame(minHeight: 44) }.disabled(store.session != nil && topic?.resource.flag("canReply") != true)
            }
            Spacer(minLength: 0)
            if post.resource.flag("canEdit") || post.resource.flag("canHide") || post.resource.flag("canDelete") {
                Menu {
                    if post.resource.flag("canEdit") { Button("编辑内容", systemImage: "pencil") { Task { await edit(post) } } }
                    if post.resource.flag("canHide") { Button(post.resource.flag("isHidden") ? "恢复内容" : "隐藏内容", systemImage: "eye.slash") { Task { await changePost(post, ["isHidden": !post.resource.flag("isHidden")]) } } }
                    if post.resource.flag("canDelete") { Button("永久删除", systemImage: "trash", role: .destructive) { deletion = Deletion(type: "posts", id: post.id) } }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.accessibilityLabel("内容操作")
            }
        }.font(.subheadline).buttonStyle(.plain).foregroundStyle(Theme.tint).disabled(busy)
    }
    @ViewBuilder private var topicToolbar: some View {
        if let topic {
            Button { store.toggleBookmark(topic) } label: { Image(systemName: store.bookmarks.contains(where: { $0.id == id }) ? "bookmark.fill" : "bookmark") }.accessibilityLabel(store.bookmarks.contains(where: { $0.id == id }) ? "取消收藏" : "收藏讨论")
            Menu {
                ShareLink(item: topic.url) { Label("分享讨论", systemImage: "square.and.arrow.up") }
                if store.session != nil {
                    Button(topic.resource.text("subscription") == "follow" ? "取消关注" : "关注讨论", systemImage: "bell") { Task { await changeTopic(["subscription": topic.resource.text("subscription") == "follow" ? NSNull() : "follow"] ) } }
                }
                if topic.resource.flag("canRename") { Button("修改标题", systemImage: "pencil") { newTitle = topic.title; renaming = true } }
                if topic.resource.flag("canHide") { Button(topic.resource.flag("isHidden") ? "恢复讨论" : "隐藏讨论", systemImage: "eye.slash") { Task { await changeTopic(["isHidden": !topic.resource.flag("isHidden")]) } } }
                if topic.resource.flag("canDelete") { Button("永久删除讨论", systemImage: "trash", role: .destructive) { deletion = Deletion(type: "discussions", id: id) } }
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("讨论操作").disabled(busy)
        }
    }
    private var replyBar: some View {
        HStack(spacing: 16) {
            Button { actionError = nil; jump = true } label: { Label("楼层", systemImage: "list.number").frame(minHeight: 44) }.disabled(posts.isEmpty)
            Spacer()
            Button { compose() } label: { Label(store.session == nil ? "登录后回复" : "回复讨论", systemImage: "square.and.pencil").frame(minHeight: 44) }.buttonStyle(.borderedProminent)
                .disabled(topic == nil || (store.session != nil && topic?.resource.flag("canReply") != true))
        }.padding(.horizontal, 16).padding(.vertical, 8).background(Theme.surface)
    }
    private func compose(quote: ForumPost? = nil) {
        editingPost = nil; composerTopic = topic
        initialContent = quote.map { "@\"\($0.author?.displayName ?? "成员")\"#p\($0.id) " } ?? ""
        if store.session == nil { replyAfterLogin = true; store.showLogin = true } else { composing = true }
    }
    private func load(reset: Bool, near: Int? = nil) async {
        if !reset && (loading || !hasNext) { return }
        if reset { generation = UUID(); posts = []; offset = 0; hasNext = false; topic = nil; lastVisibleNumber = 0; previousOffset = nil; previousError = nil; loadingEarlier = false; highlightedID = nil; scrollPostID = nil }
        let gen = generation; let session = store.session
        loading = true; error = nil; defer { if gen == generation { loading = false } }
        do {
            if reset {
                let doc = try await store.api.document("discussions/\(id)", query: [.init(name: "include", value: "user,tags")], token: session?.token)
                guard gen == generation, session == store.session else { return }
                guard let r = doc.data.first, r.id == id else { throw ForumError.message("讨论无法加载。") }
                let loaded = Topic(r, in: doc); topic = loaded; store.remember(loaded)
            }
            if let near, near > 20, try await loadWindow(near, session: session, gen: gen) { return }
            let doc = try await store.api.posts(discussionID: id, offset: offset, token: session?.token)
            try Task.checkCancellation(); guard gen == generation, session == store.session else { return }
            var ids = Set(posts.map(\.id))
            let fresh = visiblePosts(doc).filter { ids.insert($0.id).inserted }
            posts += fresh
            posts.sort { $0.resource.count("number") < $1.resource.count("number") }
            let following = doc.followingOffset(after: offset)
            hasNext = following != nil && !fresh.isEmpty
            if let following { offset = following }
        } catch is CancellationError {} catch { if gen == generation, session == store.session, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func visiblePosts(_ doc: Document) -> [ForumPost] {
        doc.data.filter { $0.type == "posts" && $0.related("discussion") == [id] }.map { ForumPost($0, in: doc) }
    }

    private func loadWindow(_ number: Int, session: LoginSession?, gen: UUID) async throws -> Bool {
        let doc = try await store.api.posts(discussionID: id, near: number, token: session?.token)
        try Task.checkCancellation()
        guard gen == generation, session == store.session else { throw CancellationError() }
        let window = visiblePosts(doc)
        guard window.contains(where: { $0.resource.count("number") == number }) else { return false }
        posts = window.sorted { $0.resource.count("number") < $1.resource.count("number") }
        previousOffset = doc.previousOffset
        previousError = nil
        offset = doc.nextOffset ?? doc.data.count
        hasNext = doc.hasNext && doc.nextOffset != nil
        return true
    }

    private func earlier(_ proxy: ScrollViewProxy) async {
        guard !loadingEarlier, let start = previousOffset, !jumping else { return }
        let gen = generation, session = store.session
        previousError = nil; loadingEarlier = true
        defer { if gen == generation { loadingEarlier = false } }
        do {
            let doc = try await store.api.posts(discussionID: id, offset: start, token: session?.token)
            try Task.checkCancellation()
            guard gen == generation, session == store.session, start == previousOffset, !jumping else { return }
            var ids = Set(posts.map(\.id))
            let fresh = visiblePosts(doc).filter { ids.insert($0.id).inserted }
            let anchor = posts.first?.id
            previousOffset = doc.previousOffset.flatMap { $0 < start && !fresh.isEmpty ? $0 : nil }
            posts.insert(contentsOf: fresh, at: 0)
            if let anchor, !fresh.isEmpty {
                await Task.yield()
                if gen == generation && !jumping { proxy.scrollTo(anchor, anchor: .top) }
            }
        } catch { if gen == generation && !Task.isCancelled { previousError = error.localizedDescription } }
    }
    private func locate(number: Int) async {
        guard !jumping && number > 0 else { return }
        if let max = topic?.resource.attributes["lastPostNumber"]?.int, max > 0, number > max { actionError = "此讨论目前最多到第 \(max) 楼。"; return }
        jumping = true; actionError = nil; defer { jumping = false }; let gen = generation
        while loading && gen == generation && !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
        }
        guard !Task.isCancelled, gen == generation else { return }
        if !posts.contains(where: { $0.resource.count("number") == number }),
           previousOffset != nil || number > (posts.last?.resource.count("number") ?? 0) + 20 {
            do {
                _ = try await loadWindow(number, session: store.session, gen: gen)
            } catch { if !Task.isCancelled { actionError = error.localizedDescription }; return }
        }
        while !Task.isCancelled && gen == generation {
            if let post = posts.first(where: { $0.resource.count("number") == number }) { scrollPostID = post.id; jump = false; return }
            if !hasNext || error != nil || (posts.last?.resource.count("number") ?? 0) > number { break }
            await load(reset: false)
        }
        if !Task.isCancelled && gen == generation { actionError = error ?? "该楼层不存在、已删除，或当前账号无权查看。" }
    }
    private func refreshPost(_ postID: String) async {
        let session = store.session
        do {
            let doc = try await store.api.document("posts/\(postID)", query: [.init(name: "include", value: "user,discussion,likes,polls,polls.options,polls.myVotes.option")], token: session?.token)
            guard session == store.session, let resource = doc.data.first, resource.id == postID, let index = posts.firstIndex(where: { $0.id == postID }) else { return }
            let oldAuthor = posts[index].author; posts[index] = ForumPost(resource, in: doc); if posts[index].author == nil { posts[index].author = oldAuthor }
        } catch { actionError = error.localizedDescription }
    }
    private func edit(_ post: ForumPost) async {
        busy = true; actionError = nil; defer { busy = false }; await ReadingCache.$forceNetwork.withValue(true) { await refreshPost(post.id) }
        guard actionError == nil, let loaded = posts.first(where: { $0.id == post.id }) else { return }
        guard loaded.resource.attributes["content"]?.string != nil else { actionError = "服务器没有提供可编辑正文，请刷新后重试。"; return }
        editingPost = loaded; composerTopic = topic; initialContent = ""; composing = true
    }
    private func changePost(_ post: ForumPost, _ attributes: [String: Any]) async {
        guard let session = store.session, !busy else { return }; busy = true; defer { busy = false }
        do {
            let doc = try await store.api.update(type: "posts", id: post.id, attributes: attributes, token: session.token)
            guard session == store.session, let resource = doc.data.first, resource.id == post.id, let index = posts.firstIndex(where: { $0.id == post.id }) else { return }; posts[index].resource = resource
        } catch { actionError = error.localizedDescription }
    }
    private func changeTopic(_ attributes: [String: Any]) async {
        guard let session = store.session, !busy else { return }; busy = true; defer { busy = false }
        do {
            let doc = try await store.api.update(type: "discussions", id: id, attributes: attributes, token: session.token)
            guard session == store.session, let resource = doc.data.first, resource.id == id else { return }; topic?.resource = resource; store.feedRevision += 1
        } catch { actionError = error.localizedDescription }
    }
    private func delete(_ target: Deletion) async {
        guard let session = store.session, !busy else { return }; busy = true; defer { busy = false; deletion = nil }
        do {
            try await store.api.delete(type: target.type, id: target.id, token: session.token); guard session == store.session else { return }
            if target.type == "discussions" { store.feedRevision += 1; dismiss() } else { posts.removeAll { $0.id == target.id } }
        } catch { actionError = error.localizedDescription }
    }
    private func markRead() {
        guard let token = store.token, lastVisibleNumber > 0 else { return }; let number = lastVisibleNumber
        Task { _ = try? await store.api.update(type: "discussions", id: id, attributes: ["lastReadPostNumber": number], token: token) }
    }
}
