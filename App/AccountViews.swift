import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var identification = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?
    enum Field { case identity, password }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("回到社区").font(.title2.bold())
                        Text("使用生如夏花论坛的现有账号登录。").foregroundStyle(Theme.secondaryText)
                    }.padding(.vertical, 12)
                }
                Section("论坛账号") {
                    TextField("用户名或邮箱", text: $identification).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().focused($focus, equals: .identity).submitLabel(.next).onSubmit { focus = .password }.accessibilityIdentifier("loginIdentity")
                    SecureField("密码", text: $password).textContentType(.password).focused($focus, equals: .password).submitLabel(.go).onSubmit { if valid && !busy { Task { await login() } } }.accessibilityIdentifier("loginPassword")
                }
                if let error { Section { Text(error).foregroundStyle(Theme.errorText).accessibilityIdentifier("loginError") } }
                Section {
                    Button { Task { await login() } } label: { HStack { Spacer(); if busy { ProgressView() }; Text(busy ? "正在登录…" : "登录"); Spacer() }.frame(minHeight: 44) }.disabled(!valid || busy).accessibilityIdentifier("loginSubmit")
                } footer: { Text("密码只发送至论坛用于登录，不保存在本机；登录令牌保存在 iOS 钥匙串中。") }
                Section {
                    NavigationLink("创建论坛账号") { RegistrationView() }
                    Link("找回密码", destination: URL(string: "https://bbs.viva-la-vita.org/")!)
                } footer: { Text("如果论坛要求安全验证，会提示在系统浏览器完成。") }
            }.scrollContentBackground(.hidden).background(Theme.canvas).navigationTitle("登录").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
                .interactiveDismissDisabled(busy)
        }
    }
    private var valid: Bool { !identification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty }
    private func login() async {
        guard valid && !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do { try await store.login(identification: identification, password: password); password = ""; dismiss() }
        catch { self.error = error is ForumError && error.localizedDescription.contains("失效") ? "用户名或密码不正确，请检查后重试。" : error.localizedDescription }
    }
}

struct ComposerView: View {
    let discussion: Topic?
    let initialTagID: String?
    var completion: (String, ForumPost?) -> Void
    var initialContent: String = ""
    var editingPost: ForumPost? = nil
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var content = ""
    @State private var primary = ""
    @State private var secondary = Set<String>()
    @State private var busy = false
    @State private var error: String?
    @State private var loaded = false
    @State private var originalOwner = ""
    @State private var discard = false
    @State private var uncertain = false
    @State private var confirmingRetry = false
    @State private var relogin = false
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var hasPoll = false
    @State private var poll = PollDraft()
    private var draftID: String? { editingPost.map { "edit-" + $0.id } ?? discussion?.id }
    private var maxPollOptions: Int { max(2, store.forum?.attributes["pollMaxOptions"]?.int ?? 10) }
    @StateObject private var attachments = AttachmentQueue()
    private var working: Bool { busy || attachments.running || attachments.importing }
    private var isReply: Bool { discussion != nil }
    private var allowedTags: [Resource] { store.tags.filter { $0.flag("canStartDiscussion") } }
    private var rootTags: [Resource] { allowedTags.filter { $0.flag("isPrimary") && $0.related("parent").isEmpty } }
    private var extraTags: [Resource] { allowedTags.filter { !$0.flag("isPrimary") || $0.related("parent").first == primary } }
    private var maxSecondary: Int { store.forum?.attributes["maxSecondaryTags"]?.int ?? 3 }
    private var minSecondary: Int { store.forum?.attributes["minSecondaryTags"]?.int ?? 0 }
    private var valid: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.files.allSatisfy { $0.bbcode != nil } && (isReply || (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !primary.isEmpty && secondary.count >= minSecondary && secondary.count <= maxSecondary))
    }
    var body: some View {
        NavigationStack {
            Form {
                if let discussion {
                    Section("回复讨论") { Text(discussion.title).font(.headline) }
                } else {
                    Section { TextField("给讨论起个标题", text: $title, axis: .vertical).font(.title2.bold()).lineLimit(2...3).padding(.vertical, 8).accessibilityIdentifier("composerTitle") }
                    Section("发布到") {
                        Picker("板块", selection: $primary) {
                            Text("请选择板块").tag("")
                            ForEach(rootTags) { Text($0.text("name")).tag($0.id) }
                        }.accessibilityIdentifier("composerTag")
                        if rootTags.isEmpty { Text("当前账号没有可发布的板块。请确认邮箱验证与论坛权限。").font(.footnote).foregroundStyle(Theme.secondaryText) }
                    }
                    if maxSecondary > 0 {
                        Section("子板块与标签（最多 \(maxSecondary) 个）") {
                            ForEach(extraTags) { tag in
                                Toggle(tag.text("name"), isOn: Binding(get: { secondary.contains(tag.id) }, set: { selected in if selected { secondary.insert(tag.id) } else { secondary.remove(tag.id) } }))
                                    .disabled(!secondary.contains(tag.id) && secondary.count >= maxSecondary)
                            }
                        }
                    }
                }
                Section {
                    ZStack(alignment: .topLeading) {
                        if content.isEmpty { Text("分享你的想法…").foregroundStyle(Theme.secondaryText).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                        NativeMarkdownEditor(text: $content, selection: $selection).frame(minHeight: 230)
                    }
                    MarkdownToolbar(text: $content, selection: $selection)
                } header: { Text("正文") } footer: { Text("支持 Markdown。输入会自动保存在本机草稿中。") }
                AttachmentPickerView(queue: attachments, canUpload: store.forum?.flag("fof-upload.canUpload") == true, submitting: busy) {
                    guard !busy, store.owner == originalOwner, store.forum?.flag("fof-upload.canUpload") == true else { return }
                    guard let token = store.token else { error = "请先登录后上传附件。"; return }
                    attachments.start(api: store.api, token: token) { code in
                        guard store.owner == originalOwner else { return }
                        let result = MarkdownEdit.insert("\n\n" + code + "\n", into: content, selection: selection)
                        content = result.0; selection = result.1
                    }
                }
                if !isReply && store.forum?.flag("discussionPollsEnabled") == true && store.forum?.flag("canStartPolls") == true {
                    Section {
                        Toggle("添加投票", isOn: $hasPoll).accessibilityIdentifier("add-poll")
                        if hasPoll { PollDraftFields(draft: $poll, maxOptions: maxPollOptions) }
                    }
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(Theme.errorText).textSelection(.enabled)
                        if uncertain { Text("网络中断时服务器可能已经收到内容。请先查看论坛，确认未发布后再重试，以免重复。") }
                        if store.session == nil || error.contains("登录") { Button("重新登录") { relogin = true } }
                    }
                }
                Section { Button("清空草稿", role: .destructive) { discard = true }.disabled(working) }
            }
            .scrollContentBackground(.hidden).background(Theme.canvas)
            .navigationTitle(editingPost != nil ? "编辑内容" : (isReply ? "写回复" : "发布讨论")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("存草稿") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if uncertain { confirmingRetry = true } else { Task { await publish() } }
                    } label: { if busy { ProgressView() } else { Text(editingPost == nil ? "发布" : "保存").bold() } }.disabled(!valid || working).accessibilityIdentifier("publish")
                }
            }
            .interactiveDismissDisabled(working)
            .sheet(isPresented: $relogin) { LoginView() }
            .task {
                if !loaded {
                    originalOwner = store.owner; title = isReply ? "" : store.savedTitle(); content = store.draft(draftID)
                    if content.isEmpty, let editingPost { content = editingPost.resource.text("content") }
                    if !initialContent.isEmpty { content += (content.isEmpty ? "" : "\n\n") + initialContent }
                    selection = NSRange(location: (content as NSString).length, length: 0)
                    if !isReply, let saved = store.pollDraft() { poll = saved; hasPoll = true }
                    if let tag = store.tags.first(where: { $0.id == initialTagID }) {
                        if let parentID = tag.related("parent").first { primary = parentID; secondary.insert(tag.id) }
                        else if tag.flag("isPrimary") { primary = tag.id } else { secondary.insert(tag.id) }
                    }
                    loaded = true
                }
                await store.refreshForum()
            }
            .onChange(of: store.owner) { _, owner in if loaded && owner != originalOwner { attachments.cancel(); error = "账号已改变，请关闭编辑器后重新撰写。" } }
            .onChange(of: content) { _, value in if loaded && store.owner == originalOwner { store.saveDraft(value, id: draftID) } }
            .onChange(of: title) { _, value in if loaded && !isReply && store.owner == originalOwner { store.saveTitle(value) } }
            .onChange(of: poll) { _, value in if loaded && !isReply && store.owner == originalOwner { store.savePollDraft(hasPoll ? value : nil) } }
            .onChange(of: hasPoll) { _, value in if loaded && !isReply && store.owner == originalOwner { store.savePollDraft(value ? poll : nil) } }
            .onChange(of: primary) { _, _ in secondary = secondary.intersection(Set(extraTags.map(\.id))) }
            .confirmationDialog("清空当前草稿？", isPresented: $discard, titleVisibility: .visible) { Button("清空", role: .destructive) { content = ""; title = ""; hasPoll = false; poll = PollDraft() }; Button("保留", role: .cancel) { } }
            .confirmationDialog("已确认论坛中没有刚才的内容？", isPresented: $confirmingRetry, titleVisibility: .visible) { Button("确认，再次发布") { Task { await publish() } }; Button("取消", role: .cancel) { } }
        }
    }
    private func publish() async {
        guard valid && !busy else { return }
        guard let token = store.token else { error = "请先登录，草稿已保留。"; return }
        guard store.owner == originalOwner else { error = "账号已经改变。请关闭编辑器后使用当前账号重新撰写。"; return }
        busy = true; error = nil; uncertain = false
        defer { busy = false }
        do {
            let result: Document
            if let editingPost { result = try await store.api.update(type: "posts", id: editingPost.id, attributes: ["content": content], token: token) }
            else if let discussion { result = try await store.api.reply(content: content, discussionID: discussion.id, token: token) }
            else { if hasPoll && store.forum?.flag("canStartPolls") != true { throw ForumError.message("当前账号没有创建投票的权限，请移除投票后重试。") }
                result = try await store.api.publish(title: title, content: content, tags: [primary] + secondary.sorted(), token: token, poll: hasPoll ? poll : nil, maxPollOptions: maxPollOptions) }
            guard store.owner == originalOwner else { throw ForumError.message("发布期间账号已改变。请使用原账号检查发布结果，原草稿已保留。") }
            guard let resource = result.data.first else { throw ForumError.message("服务器未返回发布结果，请先查看论坛确认是否已发布。") }
            store.saveDraft("", id: draftID); if !isReply { store.saveTitle(""); store.savePollDraft(nil) }
            var post = isReply ? ForumPost(resource, in: result) : nil
            if post?.author == nil { post?.author = store.user }
            completion(discussion?.id ?? resource.id, post); dismiss()
        } catch {
            self.error = error.localizedDescription
            uncertain = error is URLError || error is DecodingError || error.localizedDescription.contains("未返回")
        }
    }
}

struct AccountView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    @EnvironmentObject private var store: AppStore
    var body: some View {
        Group {
            if let user = store.user { MemberProfileView(member: user, root: true) }
            else {
                List {
                    HStack {
                        CommunityHeader(title: "我的", subtitle: "")
                        Button { navigation.push(.settings) } label: { Image(systemName: "gearshape").frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel("设置").accessibilityIdentifier("my-settings")
                    }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
                    if store.session == nil {
                        VStack(spacing: 20) {
                            Image(systemName: "person.crop.circle").font(.system(size: 64)).foregroundStyle(Theme.tint)
                            Text("登录论坛账号").font(.title2.bold())
                            Text("登录后参与讨论、回复与发布").foregroundStyle(Theme.secondaryText)
                            Button("登录论坛") { store.showLogin = true }.buttonStyle(.borderedProminent).controlSize(.large)
                        }.frame(maxWidth: .infinity).padding(.vertical, 48).listRowSeparator(.hidden).listRowBackground(Theme.canvas)
                        NavigationLink(value: ForumPage.bookmarks) { Label("收藏", systemImage: "bookmark") }.accessibilityIdentifier("my-bookmarks")
                        NavigationLink(value: ForumPage.history) { Label("浏览历史", systemImage: "clock") }.accessibilityIdentifier("my-history")
                    } else if let error = store.lastError { InlineError(message: error) { Task { await store.refreshForum() } } }
                    else { ProgressView("正在加载账号…") }
                }.listStyle(.plain).communityPage(root: true)

            }
        }
    }
}

struct ProfileStat: View {
    let value: String
    let title: String
    var body: some View { VStack(spacing: 6) { Text(value).font(.title3.bold()); Text(title).font(.caption).foregroundStyle(Theme.secondaryText) }.frame(maxWidth: .infinity) }
}

struct ReadingHistoryView: View {
    @EnvironmentObject private var store: AppStore
    @State private var clearing = false
    var body: some View {
        List {
            if store.history.isEmpty { ContentUnavailableView("还没有浏览记录", systemImage: "clock", description: Text("打开过的讨论会保存在这里，最多保留 100 条。")) }
            ForEach(store.history) { topic in NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) }.listRowBackground(Theme.canvas) }
        }.listStyle(.plain).communityPage().navigationTitle("浏览历史")
            .toolbar { if !store.history.isEmpty { Button("清空") { clearing = true } } }
            .confirmationDialog("清空此账号在本机的浏览历史？", isPresented: $clearing, titleVisibility: .visible) { Button("清空历史", role: .destructive) { store.clearHistory() } }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("biometricLock") private var biometricLock = false
    @State private var logout = false
    @State private var enabling = false
    @State private var error: String?
    var body: some View {
        Form {
            Section {
                NavigationLink(value: ForumPage.reading) {
                    Label { VStack(alignment: .leading, spacing: 5) { Text("阅读与隐私"); Text("主题、排版、隐私保护与缓存").font(.caption).foregroundStyle(Theme.secondaryText) } } icon: { Image(systemName: "textformat.size") }
                }.accessibilityIdentifier("reading-settings")
                Toggle("Face ID / Touch ID 解锁", isOn: Binding(get: { biometricLock }, set: { value in
                    if value { Task { await enableLock() } } else { biometricLock = false }
                })).disabled(enabling)
                Text("开启后，启动和从后台返回时需要身份验证，也可使用设备密码解锁。").font(.footnote).foregroundStyle(Theme.secondaryText)
                if store.session != nil { NavigationLink(value: ForumPage.account) { Label("账号设置", systemImage: "person.crop.circle") }.accessibilityIdentifier("account-settings") }
            }
            Section {
                NavigationLink(value: ForumPage.network) { NetworkSettingsLabel() }
                    .accessibilityIdentifier("network-settings")
            }
            Section("下载与保存") {
                NavigationLink(value: ForumPage.videos) { Label("视频与下载", systemImage: "play.rectangle") }
                    .accessibilityIdentifier("my-videos")
                Text("已下载的视频可在这里离线观看。下载时请保持 App 在前台。").font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            Section("社区") {
                Link("社区指南", destination: URL(string: "https://viva-la-vita.org/introduction/guideline")!)
                Link("用户协议", destination: URL(string: "https://viva-la-vita.org/introduction/terms")!)
            }
            Section { LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—") }
            if store.session != nil { Section { Button("退出此设备的登录", role: .destructive) { logout = true } } }
        }.communityPage().navigationTitle("设置")
            .confirmationDialog("退出后清除此设备的登录令牌，收藏和草稿按账号保留。", isPresented: $logout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { store.logout() }
            }
            .alert("无法开启解锁保护", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
    private func enableLock() async {
        guard !enabling else { return }; enabling = true; defer { enabling = false }
        do { try await SessionLock.authorizeEnabling(); biometricLock = true } catch { self.error = error.localizedDescription }
    }
}

struct MemberProfileView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    let member: Resource
    let root: Bool
    init(member: Resource, initialSelection: Int = 1, root: Bool = false) {
        self.root = root; self.member = member; _selection = State(initialValue: initialSelection)
    }
    @EnvironmentObject private var store: AppStore
    @StateObject private var feed = FeedModel()
    @State private var user: Resource?
    @State private var selection = 1
    @State private var replies: [ForumPost] = []
    @State private var error: String?
    @State private var loading = false
    @State private var next = false
    @State private var offset = 0
    @State private var generation = UUID()
    private var displayed: Resource { user ?? member }
    var body: some View {
        List {
            if root {
                HStack {
                    Text("我的").font(.title2.bold()); Spacer()
                    Button { navigation.push(.settings) } label: { Image(systemName: "gearshape").frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel("设置").accessibilityIdentifier("my-settings")
                }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            }
            VStack(spacing: 14) {
                AvatarView(user: displayed, size: 78)
                Text(displayed.displayName).font(.title2.bold())
                Text("@" + displayed.text("username")).font(.subheadline).foregroundStyle(Theme.secondaryText)
                if !displayed.text("bio").isEmpty { Text(displayed.text("bio")).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center) }
                HStack {
                    Button { selection = 1 } label: { ProfileStat(value: displayed.attributes["commentCount"]?.int.map(String.init) ?? "—", title: "回复") }.buttonStyle(.plain).accessibilityIdentifier("my-posts")
                    Button { selection = 0 } label: { ProfileStat(value: displayed.attributes["discussionCount"]?.int.map(String.init) ?? "—", title: "主题") }.buttonStyle(.plain).accessibilityIdentifier("my-topics")
                    ProfileStat(value: forumDate(displayed.text("joinTime")).map { $0.formatted(.dateTime.year().month()) } ?? "—", title: "加入")
                }.padding(.top, 8)
            }.frame(maxWidth: .infinity).padding(.vertical, 20).listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            if root {
                HStack(spacing: 20) {
                    Button { navigation.push(.bookmarks) } label: { Label("收藏", systemImage: "bookmark").frame(maxWidth: .infinity, minHeight: 44) }.accessibilityIdentifier("my-bookmarks")
                    Button { navigation.push(.history) } label: { Label("历史", systemImage: "clock").frame(maxWidth: .infinity, minHeight: 44) }.accessibilityIdentifier("my-history")
                    Button { navigation.push(.following) } label: { Label("关注", systemImage: "bell").frame(maxWidth: .infinity, minHeight: 44) }.accessibilityIdentifier("my-following")
                }.buttonStyle(.plain).font(.subheadline).frame(maxWidth: .infinity, minHeight: 44).listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            }
            Picker("内容", selection: $selection) { Text("回复").tag(1); Text("主题").tag(0) }.pickerStyle(.segmented).listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            if let error { InlineError(message: error) { Task { if next { await loadReplies(false) } else { await refreshProfile() } } } }
            if user == nil && error == nil { ProgressView("正在加载资料…") }
            if selection == 0 {
                if let error = feed.error { InlineError(message: error) { Task { await loadTopics(!feed.hasNext) } } }
                ForEach(feed.topics) { topic in NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) }.listRowBackground(Theme.canvas) }
                if feed.loading && !feed.hasNext { ProgressView() }
                if user != nil && !feed.loading && feed.topics.isEmpty && feed.error == nil && error == nil { ContentUnavailableView("还没有公开主题", systemImage: "text.bubble") }
                if feed.hasNext && feed.error == nil { PageTrigger(cursor: feed.offset) { await loadTopics(false) } }
            } else {
                ForEach(replies) { post in
                    if let discussionID = post.resource.related("discussion").first {
                        let blocks = NativeHTML.parse(post.content.body)
                        ForEach(blocks.filter { $0.kind == .video }) { block in
                            if let url = block.url {
                                let source = VideoSource(url: url, attachmentID: block.attachmentID, filename: block.caption, fileSize: block.attachmentSize)
                                PostVideo(source: source).id(source)
                                    .environment(\.forumPostID, post.id)
                                    .padding(.top, 12).listRowBackground(Theme.canvas).listRowSeparator(.hidden)
                            }
                        }
                        NavigationLink(value: ForumPage.reply(post.id, author: member.id, discussion: discussionID)) {
                            VStack(alignment: .leading, spacing: 10) {
                                let preview = TopicPreview(blocks: blocks, imageLimit: .max)
                                if let target = post.content.target { ReplyLabel(target: target) }
                                if !preview.excerpt.isEmpty {
                                    Text(preview.excerpt).font(.body).foregroundStyle(.primary).lineLimit(4)
                                }
                                if !preview.images.isEmpty {
                                    HStack(spacing: 6) {
                                        ForEach(0..<min(3, preview.images.count), id: \.self) { i in
                                            CommunityThumbnail(url: preview.images[i])
                                                .frame(maxWidth: .infinity)
                                                .frame(height: preview.images.count == 1 ? 148 : 98)
                                                .overlay {
                                                    if i == 2 && preview.images.count > 3 {
                                                        Color.black.opacity(0.43).clipShape(RoundedRectangle(cornerRadius: 10))
                                                        Text("+\(preview.images.count - 3)").font(.headline).foregroundStyle(.white)
                                                    }
                                                }
                                        }
                                    }
                                }
                                if let discussion = post.discussion { Text("回复于：" + discussion.text("title")).font(.caption).foregroundStyle(Theme.tint).lineLimit(2) }
                                HStack {
                                    if let date = forumDate(post.resource.text("createdAt")) { Text(date, style: .date) }
                                    Spacer(); Text("#\(post.resource.count("number"))")
                                }.font(.caption).foregroundStyle(Theme.secondaryText)
                            }.padding(.vertical, 12)
                        }.listRowBackground(Theme.canvas)
                    }
                }
                if loading && !next { ProgressView() }
                if user != nil && !loading && replies.isEmpty && error == nil { ContentUnavailableView("还没有公开发言", systemImage: "bubble.right") }
                if next && error == nil { PageTrigger(cursor: offset) { await loadReplies(false) } }
            }
        }.listStyle(.plain).communityPage(root: root).navigationTitle(root ? "我的" : "个人资料").navigationBarTitleDisplayMode(.inline)

            .loadOnce(id: "\(member.id)-\(selection)-\(store.accountRevision)") { await refreshProfile() }
            .refreshReading { await refreshProfile() }
    }
    private func refreshProfile() async {
        let snapshot = store.session
        user = nil; error = nil; loading = false; feed.clear(); replies = []; offset = 0; next = false
        generation = UUID(); let gen = generation
        do {
            let resolved = try await store.api.member(id: member.id, token: snapshot?.token)
            try Task.checkCancellation()
            guard gen == generation, snapshot == store.session else { return }
            user = resolved
            if selection == 0 { await loadTopics(true) } else { await loadReplies(true) }
        } catch is CancellationError {} catch { if gen == generation && snapshot == store.session { self.error = error.localizedDescription } }
    }
    private func loadTopics(_ reset: Bool) async {
        guard let user else { return }
        await feed.load(api: store.api, token: store.token, query: "", tag: nil, sort: "-createdAt", reset: reset, author: user)
    }
    private func loadReplies(_ reset: Bool) async {
        guard let user else { return }
        if !reset && loading { return }
        if reset { generation = UUID(); replies = []; offset = 0; next = false }
        let gen = generation; let owner = store.owner
        loading = true; error = nil
        defer { if gen == generation { loading = false } }
        do {
            let doc = try await store.api.memberPosts(author: user, offset: offset, token: store.token)
            try Task.checkCancellation()
            guard gen == generation, owner == store.owner else { return }
            var ids = Set(replies.map(\.id))
            let fresh = doc.data.filter { ids.insert($0.id).inserted }
            replies += fresh.filter { !$0.flag("isHidden") }.map { ForumPost($0, in: doc) }
            let following = doc.followingOffset(after: offset)
            next = following != nil && !fresh.isEmpty
            if let following { offset = following }
        } catch is CancellationError {} catch { if gen == generation && owner == store.owner && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct MyDiscussionsView: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var model = FeedModel()
    var body: some View {
        List {
            if let error = model.error { InlineError(message: error) { Task { await load(!model.hasNext) } } }
            ForEach(model.topics) { topic in NavigationLink(value: ForumPage.topic(topic.id)) { TopicRow(topic: topic) } }
            if model.loading && !model.hasNext { ProgressView() }
            if !model.loading && model.topics.isEmpty && model.error == nil { ContentUnavailableView("还没有发布讨论", systemImage: "square.and.pencil") }
            if model.hasNext && model.error == nil { PageTrigger(cursor: model.offset) { await load(false) } }
        }.listStyle(.plain).communityPage().navigationTitle("我的讨论").loadOnce(id: store.accountRevision) { await load(true) }.refreshReading { await load(true) }
    }
    private func load(_ reset: Bool) async {
        let snapshot = store.session
        if reset { model.clear() }
        guard let snapshot else { return }
        do {
            let member = try await store.api.member(id: String(snapshot.userId), token: snapshot.token)
            try Task.checkCancellation()
            guard snapshot == store.session else { return }
            await model.load(api: store.api, token: snapshot.token, query: "", tag: nil, sort: "-createdAt", reset: reset, author: member)
        } catch is CancellationError {} catch { if snapshot == store.session { model.error = error.localizedDescription } }
    }
}
