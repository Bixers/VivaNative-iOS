import SwiftUI

struct NotificationTarget {
    let discussionID: String
    let number: Int?
    let postID: String?
    let title: String
    init?(notification: Resource, included: [Resource]) {
        let relation = notification.relationships["subject"]?.object["data"]?.object ?? [:]
        guard let subject = included.first(where: { $0.id == relation["id"]?.string && $0.type == relation["type"]?.string }) else { return nil }
        if subject.type == "discussions" {
            discussionID = subject.id; postID = nil
            number = notification.attributes["content"]?.object["postNumber"]?.int
            title = subject.text("title")
        } else if subject.type == "posts", let id = subject.related("discussion").first {
            discussionID = id; postID = subject.id; number = subject.attributes["number"]?.int
            title = included.first(where: { $0.type == "discussions" && $0.id == id })?.text("title") ?? "查看相关讨论"
        } else { return nil }
    }
}

struct NotificationsView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    @EnvironmentObject private var store: AppStore
    @AppStorage("hideNotificationPreview") private var hidePreview = false
    @State private var notifications: [Resource] = []
    @State private var included: [Resource] = []
    @State private var error: String?
    @State private var loading = false
    @State private var marking = false
    @State private var hasNext = false
    @State private var offset = 0
    @State private var generation = UUID()
    var body: some View {
        List {
            HStack(alignment: .top) {
                CommunityHeader(title: "消息", subtitle: "论坛通知")
                if store.session != nil { Button("全部已读") { Task { await markAllRead() } }.font(.subheadline).frame(minHeight: 44).padding(.top, 16).disabled(marking || notifications.allSatisfy { $0.flag("isRead") }).accessibilityIdentifier("mark-all-read") }
            }.listRowSeparator(.hidden).listRowBackground(Theme.canvas)
            if store.session == nil {
                ContentUnavailableView("登录后查看消息", systemImage: "bell", description: Text("回复、提及和关注动态会出现在这里"))
                Button("登录论坛") { store.showLogin = true }.buttonStyle(.borderedProminent)
            }
            if let error { InlineError(message: error) { Task { await load(reset: !hasNext) } } }
            ForEach(notifications) { notification in
                if let target = NotificationTarget(notification: notification, included: included) {
                    Button {
                        navigation.push(.topic(target.discussionID, number: target.number, post: target.postID))
                        Task { await markRead(notification) }
                    } label: { row(notification, title: target.title, number: target.number) }.buttonStyle(.plain)
                } else { Button { Task { await markRead(notification) } } label: { row(notification, title: "论坛有一条新动态", number: nil) }.buttonStyle(.plain) }
            }.listRowBackground(Theme.canvas)
            if loading && !hasNext { ProgressView() }
            if store.session != nil && notifications.isEmpty && !loading && error == nil { ContentUnavailableView("暂时没有通知", systemImage: "bell").listRowBackground(Theme.canvas).listRowSeparator(.hidden) }
            if hasNext && error == nil { PageTrigger(cursor: offset) { await load(reset: false) } }
        }.listStyle(.plain).communityPage(root: true)
            .loadOnce(id: store.accountRevision) { await load(reset: true) }.refreshReading { await load(reset: true) }
    }
    private func row(_ n: Resource, title: String, number: Int?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if hidePreview { Image(systemName: "bell").foregroundStyle(Theme.tint).frame(width: 36, height: 36) }
            else { AvatarView(user: included.first { $0.type == "users" && $0.id == n.related("fromUser").first }) }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(hidePreview ? "论坛通知" : title).font(n.flag("isRead") ? .body : .headline)
                    if !n.flag("isRead") { Circle().fill(Theme.tint).frame(width: 7, height: 7).accessibilityLabel("未读") }
                }
                if !hidePreview {
                    let kind = n.text("contentType")
                    Text(["postLiked": "赞了你的回复", "postMentioned": "在帖子中提到了你", "userMentioned": "在回复中提到了你", "newPost": "你关注的讨论有新回复", "discussionRenamed": "讨论标题已更新"][kind] ?? "论坛有一条新动态").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    if let number, number > 0 { Text("点击跳转到第 \(number) 楼").font(.caption).foregroundStyle(Theme.tint) }
                } else { Text("通知预览已隐藏").font(.subheadline).foregroundStyle(Theme.secondaryText) }
                if let date = forumDate(n.text("createdAt")) { Text(date, style: .relative).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
        }.padding(.vertical, 12)
    }
    private func load(reset: Bool) async {
        if loading && !reset { return }
        if reset { generation = UUID(); notifications = []; included = []; offset = 0; hasNext = false; error = nil }
        guard let session = store.session else { loading = false; return }
        let gen = generation; loading = true
        defer { if gen == generation { loading = false } }
        do {
            let doc = try await store.api.document("notifications", query: [.init(name: "page[offset]", value: String(offset)), .init(name: "page[limit]", value: "20"), .init(name: "include", value: "fromUser,subject,subject.discussion")], token: session.token)
            try Task.checkCancellation(); guard gen == generation, session == store.session else { return }
            var ids = Set(notifications.map(\.id))
            let fresh = doc.data.filter { ids.insert($0.id).inserted }
            notifications += fresh
            for resource in doc.included { included.removeAll { $0.type == resource.type && $0.id == resource.id }; included.append(resource) }
            let following = doc.followingOffset(after: offset)
            hasNext = following != nil && !fresh.isEmpty
            if let following { offset = following }
            error = nil
        } catch is CancellationError {} catch { if gen == generation && session == store.session && !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func markRead(_ notification: Resource) async {
        guard let session = store.session, !notification.flag("isRead") else { return }
        do {
            _ = try await store.api.update(type: "notifications", id: notification.id, attributes: ["isRead": true], token: session.token)
            guard session == store.session else { return }
            if let i = notifications.firstIndex(where: { $0.id == notification.id }) { notifications[i].attributes["isRead"] = .bool(true) }
        } catch { if session == store.session { self.error = error.localizedDescription } }
    }
    private func markAllRead() async {
        guard let session = store.session, !marking else { return }; marking = true; defer { marking = false }
        do {
            try await store.api.markAllRead(userID: String(session.userId), token: session.token)
            guard session == store.session else { return }
            for i in notifications.indices { notifications[i].attributes["isRead"] = .bool(true) }
        } catch { if session == store.session { self.error = error.localizedDescription } }
    }
}
