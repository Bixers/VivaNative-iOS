import SwiftUI
import SwiftSoup
import AVKit

struct ContentBlock: Identifiable {
    enum Kind: Equatable { case text, heading, quote, code, image, video, audio, link, attachment, spoiler, rule }
    let id: Int
    var kind: Kind
    var text: AttributedString = AttributedString()
    var url: URL?
    var attachmentID: String? = nil
    var attachmentSize = ""
    var caption: String = ""
    var nestedHTML: String = ""
}

enum NativeHTML {
    static func safeURL(_ value: String) -> URL? {
        guard !value.isEmpty, let url = URL(string: value, relativeTo: ForumSite.mirror.home)?.absoluteURL,
              ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        // All remote media and navigation use TLS when a site HTTP URL appears in stored posts.
        if url.scheme == "http", let host = url.host, ForumSite(rawValue: host.lowercased()) != nil {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false); c?.scheme = "https"; return c?.url
        }
        return url
    }
    static func parse(_ html: String) -> [ContentBlock] {
        guard let body = try? SwiftSoup.parseBodyFragment(html).body() else { return [] }
        var result: [ContentBlock] = []
        var pending = AttributedString()
        func append(_ kind: ContentBlock.Kind, _ text: AttributedString = AttributedString(), url: URL? = nil, caption: String = "", nestedHTML: String = "") {
            result.append(ContentBlock(id: result.count, kind: kind, text: text, url: url, caption: caption, nestedHTML: nestedHTML))
        }
        func flush() {
            if !String(pending.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { append(.text, pending) }
            pending = AttributedString()
        }
        func inline(_ node: Node) -> AttributedString {
            if let t = node as? TextNode { return AttributedString(t.getWholeText()) }
            guard let e = node as? Element else { return AttributedString() }
            let tag = e.tagName().lowercased()
            if ["script", "style", "iframe", "object"].contains(tag) { return AttributedString() }
            if tag == "br" { return AttributedString("\n") }
            if tag == "img" { return AttributedString((try? e.attr("alt")) ?? "") }
            var value = e.getChildNodes().reduce(AttributedString()) { $0 + inline($1) }
            if ["b", "strong"].contains(tag) { value.inlinePresentationIntent = .stronglyEmphasized }
            if ["i", "em"].contains(tag) { value.inlinePresentationIntent = .emphasized }
            if tag == "code" { value.font = .system(.body, design: .monospaced) }
            if ["s", "del"].contains(tag) { value.strikethroughStyle = Text.LineStyle(pattern: .solid) }
            if tag == "a", let url = safeURL((try? e.attr("href")) ?? "") { value.link = url }
            return value
        }
        func walk(_ node: Node) {
            guard let e = node as? Element else { pending += inline(node); return }
            let tag = e.tagName().lowercased()
            if ["script", "style", "noscript", "object"].contains(tag) { return }
            let classes = (try? e.className()) ?? ""
            if tag == "details" || classes.lowercased().contains("spoiler") {
                flush(); append(.spoiler, inline(e), caption: "隐藏内容，点按展开", nestedHTML: (try? e.html()) ?? ""); return
            }
            if let uuid = try? e.attr("data-fof-upload-download-uuid"), AttachmentSession.fileID(uuid) != nil {
                flush()
                let endpoint = ForumAPI.baseURL.appendingPathComponent("fof/download").appendingPathComponent(uuid)
                if let attachment = VideoSource.attachmentMetadata(e) {
                    append(.video, url: endpoint, caption: attachment.name)
                    result[result.count - 1].attachmentSize = attachment.size
                    result[result.count - 1].attachmentID = uuid
                } else {
                    append(.attachment, url: endpoint, caption: (try? e.text()) ?? "附件")
                }
                return
            }
            if ["video","a","img","iframe"].contains(tag), let video = VideoSource.find(e) {
                flush()
                append(.video, url: video)
                return
            }
            if tag == "img" {
                if classes.contains("emoji") { pending += inline(e); return }
                flush()
                let sources = ["data-src", "data-original", "data-lazy-src", "src"]
                let image = sources.compactMap { key -> URL? in
                    guard let value = try? e.attr(key),
                          let url = safeURL(value.trimmingCharacters(in: .whitespacesAndNewlines)),
                          url.scheme == "https", url.host != nil, url.user == nil else { return nil }
                    return url
                }.first
                if let url = image {
                    append(.image, url: url, caption: (try? e.attr("alt")) ?? "图片")
                } else { append(.text, AttributedString("图片无法通过安全连接加载。")) }
                return
            }
            if ["video", "audio", "iframe"].contains(tag) {
                flush()
                let source = (try? e.attr("src")) ?? ""
                let nested = (try? e.select("source").first()?.attr("src")) ?? ""
                if let url = safeURL(source.isEmpty ? nested : source) {
                    append(tag == "iframe" ? .link : (tag == "video" ? .video : .audio), url: url, caption: tag == "iframe" ? "打开外部内容" : "播放媒体")
                }
                return
            }
            if tag == "hr" { flush(); append(.rule); return }
            if tag == "pre" { flush(); append(.code, AttributedString((try? e.text()) ?? "")); return }
            if tag == "blockquote" { flush(); append(.quote, inline(e), nestedHTML: (try? e.html()) ?? ""); return }
            if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) { flush(); append(.heading, inline(e)); return }
            if tag == "li" { flush(); pending += AttributedString("• ") }
            if tag == "tr" { flush() }
            if tag == "td" || tag == "th" { pending += inline(e) + AttributedString("    "); return }
            let blocks = ["p", "div", "ul", "ol", "li", "section", "article", "table", "tbody", "tr"]
            if blocks.contains(tag) {
                if tag != "li" { flush() }
                for child in e.getChildNodes() { walk(child) }
                flush()
            } else if ((try? e.select("img,video,audio,iframe,a[href],[data-fof-upload-download-uuid]").size()) ?? 0) > 0 {
                for child in e.getChildNodes() { walk(child) }
            } else { pending += inline(e) }
        }
        for node in body.getChildNodes() { walk(node) }
        flush()
        return result
    }
}

struct NativePostContent: View {
    let html: String
    @State private var blocks: [ContentBlock] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(blocks) { block in
                switch block.kind {
                case .text: Text(block.text).modifier(ReadingText()).textSelection(.enabled)
                case .heading: Text(block.text).font(.title3.weight(.semibold)).textSelection(.enabled)
                case .quote:
                    VStack(alignment: .leading, spacing: 8) {
                        Label("引用", systemImage: "quote.opening").font(.caption).foregroundStyle(Theme.secondaryText)
                        AnyView(NativePostContent(html: block.nestedHTML))
                    }.padding().frame(maxWidth: .infinity, alignment: .leading).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                case .code:
                    ScrollView(.horizontal) { Text(block.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding() }
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                case .image: if let url = block.url { NativeImage(url: url, caption: block.caption) }
                case .video:
                    if let url = block.url {
                        let source = VideoSource(url: url, attachmentID: block.attachmentID, filename: block.caption, fileSize: block.attachmentSize)
                        PostVideo(source: source).id(source)
                    }
                case .audio: if let url = block.url { NativeMedia(url: url, audioOnly: true) }
                case .link: if let url = block.url { Link(block.caption, destination: url).frame(minHeight: 44) }
                case .attachment: if let url = block.url { AttachmentDownloadView(uuid: url.lastPathComponent, title: block.caption) }
                case .spoiler:
                    DisclosureGroup(block.caption) { AnyView(NativePostContent(html: block.nestedHTML)).padding(.top, 8) }
                case .rule: Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .loadOnce(id: html) { blocks = NativeHTML.parse(html) }
    }
}

struct NativeImage: View {
    let url: URL
    let caption: String
    @State private var expanded = false
    @AppStorage("blurImages") private var blurImages = false
    var body: some View {
        Button { expanded = true } label: {
            ForumImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure: Label("图片加载失败，点按查看", systemImage: "photo").padding()
                default: ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                }
            }.frame(maxWidth: .infinity).blur(radius: blurImages ? 18 : 0).overlay { if blurImages { Label("点按查看图片", systemImage: "eye.slash").padding().background(Theme.surface, in: Capsule()) } }.clipShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityLabel(caption.isEmpty ? "查看图片" : caption)
        .sheet(isPresented: $expanded) {
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    ForumImage(url: url) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFit().containerRelativeFrame(.horizontal)
                        case .failure: Text("图片加载失败，请检查网络。").padding()
                        default: ProgressView().padding(60)
                        }
                    }
                }.navigationTitle("图片").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { expanded = false } }; ToolbarItem(placement: .bottomBar) { ShareLink(item: url) } }
            }
        }
    }
}

struct NativeMedia: View {
    @Environment(\.scenePhase) private var phase
    let url: URL
    let audioOnly: Bool
    @State private var player: AVPlayer?
    @State private var retainedRoute: ForumRoute?
    @State private var playbackError = false
    var body: some View {
        VStack(alignment: .leading) {
            if let player { VideoPlayer(player: player).frame(height: audioOnly ? 96 : 230) }
            else { Button { let route = ForumNetwork.shared.current
                guard let target = route.playbackURL(url) else { playbackError = true; return }
                retainedRoute = route; playbackError = false
                player = AVPlayer(url: target); player?.play() } label: { Label(audioOnly ? "播放音频" : "播放视频", systemImage: "play.circle.fill").frame(maxWidth: .infinity, minHeight: audioOnly ? 64 : 180) }.buttonStyle(.bordered) }
            if playbackError { Text("无法连接媒体，请在网络设置中检查节点。").font(.footnote).foregroundStyle(Theme.errorText) }
            AttachmentDownloadView(mediaURL: url, title: audioOnly ? "下载音频" : "下载视频")
        }.onDisappear { player?.pause(); player = nil; retainedRoute = nil }
        .onChange(of: phase) { _, state in
            if state == .background && retainedRoute?.tunnel != nil {
                player?.pause()
                player = nil
                retainedRoute = nil
            }
        }
    }
}
