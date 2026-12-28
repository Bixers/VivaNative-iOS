import SwiftUI
import SwiftSoup

struct ReplyTarget {
    let name: String
    let discussion: String?
    let number: Int?
    var title: String {
        "回复 @\(name)" + (number.map { " · \($0) 楼" } ?? "")
    }
}

struct ReplyContent {
    private(set) var body: String
    private(set) var target: ReplyTarget?

    init(html: String, document: Document? = nil) {
        body = html
        guard html.localizedCaseInsensitiveContains("postmention") || html.contains("data-mention-type") else { return }
        // Only lift a leading post mention out of the text. Keep ordinary
        // @mentions, links, quoted replies and hidden content intact.
        do {
            guard let root = try SwiftSoup.parseBodyFragment(html).body() else { return }
            var container = root
            for _ in 0..<8 {
                guard let first = container.getChildNodes().first(where: { node in
                    if let text = node as? TextNode {
                        return !text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    return node is Element
                }) as? Element else { return }
                let classes = try first.className().lowercased()
                guard !classes.contains("spoiler") else { return }
                if ["p", "div", "span", "strong"].contains(first.tagName()) {
                    container = first
                    continue
                }
                guard first.tagName() == "a" else { return }
                let type = try first.attr("data-mention-type")
                guard classes.split(whereSeparator: { $0.isWhitespace }).contains("postmention") || type == "post" else { return }
                let referenced = document?.find("posts", try first.attr("data-id"))
                let link = NativeHTML.safeURL(try first.attr("href")).flatMap { ForumLink.destination($0) }
                let attributeNumber = Int(try first.attr("data-number"))
                let floor = link?.number ?? attributeNumber ?? referenced?.attributes["number"]?.int
                let discussion = link?.discussion ?? referenced?.related("discussion").first
                var name = try first.text().trimmingCharacters(in: .whitespacesAndNewlines)
                if name.hasPrefix("@") { name.removeFirst() }
                if name.isEmpty, let referenced { name = document?.user(for: referenced)?.displayName ?? "" }
                guard !name.isEmpty else { return }
                try first.remove()
                let remainder = try root.html()
                body = remainder
                target = ReplyTarget(name: name, discussion: discussion, number: floor.flatMap { $0 > 0 ? $0 : nil })
                return
            }
        } catch { return }
    }
}

struct ReplyLabel: View {
    let target: ReplyTarget
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrowshape.turn.up.left.fill").font(.caption)
            Text(target.title).font(.subheadline.weight(.medium)).lineLimit(2)
        }
        .foregroundStyle(Theme.tint)
        .accessibilityElement(children: .ignore).accessibilityLabel(target.title)
    }
}

struct PostIdentity: View {
    let post: ForumPost
    let ownerID: String?
    @EnvironmentObject private var navigation: ForumNavigation
    @Environment(\.dynamicTypeSize) private var typeSize
    private var floor: Int { post.resource.count("number") }
    private var isOwner: Bool { ownerID != nil && post.author?.id == ownerID }
    private var name: String { post.author?.displayName ?? "已注销用户" }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let author = post.author { navigation.push(.member(PageResource(author))) }
            } label: {
                HStack(spacing: 10) {
                    AvatarView(user: post.author, size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            if isOwner {
                                Text("楼主").font(.caption2.bold()).foregroundStyle(Theme.tint)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 5)).fixedSize()
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 7) { metadata }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 2) { metadata }
                        }.font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(post.author == nil)
                .accessibilityLabel("查看\(name)的资料")
            Spacer(minLength: 0)
            if floor > 0 {
                Text("\(floor) 楼").font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.secondaryText.opacity(0.10), in: Capsule())
            }
        }
    }

    @ViewBuilder private var metadata: some View {
        if let id = post.author?.id { Text("UID \(id)") }
        if let date = forumDate(post.resource.text("createdAt")) { Text(date, style: .date) }
        if !post.resource.text("editedAt").isEmpty { Text("已编辑") }
    }
}

struct ReplyContextLine: View {
    let post: ForumPost
    let open: (ReplyTarget) -> Void
    var body: some View {
        if let target = post.content.target {
            if target.number != nil {
                Button { open(target) } label: {
                    HStack(spacing: 8) {
                        ReplyLabel(target: target)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Theme.tint)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(Theme.brandSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).accessibilityLabel(target.title)
            } else { ReplyLabel(target: target) }
        } else if post.resource.count("number") > 1 {
            Label("回复主题", systemImage: "bubble.left").font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }
}
