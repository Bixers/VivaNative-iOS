import SwiftUI

/// A profile entry identifies one post, not the first post of its parent discussion.
struct MemberPostView: View {
    @EnvironmentObject private var navigation: ForumNavigation
    let postID: String
    let authorID: String
    let discussionID: String
    @EnvironmentObject private var store: AppStore
    @State private var post: ForumPost?
    @State private var discussion: Resource?
    @State private var error: String?
    @State private var loading = false
    @State private var generation = UUID()

    var body: some View {
        List {
            if let error { InlineError(message: error) { Task { await load() } } }
            if loading { ProgressView("正在加载发言…") }
            if let post {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        PostIdentity(post: post, ownerID: discussion?.related("user").first)
                        if post.resource.flag("isHidden") {
                            Label("这条内容已隐藏", systemImage: "eye.slash")
                        } else {
                            ReplyContextLine(post: post) { target in
                                navigation.push(.topic(target.discussion ?? discussionID, number: target.number))
                            }
                            NativePostContent(html: post.content.body).environment(\.forumPostID, post.id)
                        }
                    }.padding(.vertical, 8)
                }
                Section("所在讨论") {
                    NavigationLink(value: ForumPage.topic(discussionID, number: post.resource.count("number"))) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let discussion { Text(discussion.text("title")).font(.headline) }
                            Text("查看完整讨论与回复").font(.subheadline).foregroundStyle(Theme.tint)
                        }.padding(.vertical, 8)
                    }
                }
            }
        }.listStyle(.insetGrouped).communityPage().navigationTitle("发言详情").navigationBarTitleDisplayMode(.inline)
            .loadOnce(id: "\(postID)-\(store.accountRevision)") { await load() }
            .refreshReading { await load() }
    }

    private func load() async {
        generation = UUID(); let gen = generation; let snapshot = store.session
        post = nil; discussion = nil; error = nil; loading = true
        defer { if gen == generation { loading = false } }
        do {
            let doc = try await store.api.memberPost(id: postID, authorID: authorID, token: snapshot?.token)
            try Task.checkCancellation()
            guard gen == generation, snapshot == store.session else { return }
            guard let resource = doc.data.first, resource.related("discussion") == [discussionID] else {
                throw ForumError.message("这条发言所属的讨论不匹配，请返回刷新。")
            }
            post = ForumPost(resource, in: doc)
            discussion = doc.find("discussions", discussionID)
        } catch is CancellationError {} catch {
            if gen == generation && snapshot == store.session { self.error = error.localizedDescription }
        }
    }
}
