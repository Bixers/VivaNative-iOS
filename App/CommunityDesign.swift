import SwiftUI
import ImageIO

extension Theme {
    static let canvas = adaptive(0xF7F5F2, 0x101419)
    static let onTint = adaptive(0xFFFFFF, 0x101419)
    static let surface = adaptive(0xFFFDF9, 0x171C22)
    static let raised = adaptive(0xFFFFFF, 0x1C232B)
    static func board(_ tag: Resource?) -> Color {
        var hex = (tag?.text("color") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        if hex.count == 6, let value = UInt32(hex, radix: 16) {
            return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
        }
        let colors: [Color] = [.init(red: 0.20, green: 0.47, blue: 0.62), .init(red: 0.64, green: 0.43, blue: 0.12), .init(red: 0.56, green: 0.30, blue: 0.60), .init(red: 0.24, green: 0.50, blue: 0.41)]
        let index = (tag?.id.utf8.reduce(0) { $0 + Int($1) } ?? 0) % colors.count
        return colors[index]
    }
}

struct BoardChip: View {
    let tag: Resource
    var body: some View {
        Text(tag.text("name")).font(.caption.weight(.semibold)).foregroundStyle(Theme.tint)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.board(tag).opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct CommunityHeader: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var compact: Bool { verticalSizeClass == .compact }
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(compact ? .title2.bold() : .largeTitle.bold()).foregroundStyle(.primary)
            if !compact && !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(maxWidth: .infinity, alignment: .leading).padding(.top, compact ? 8 : 16).padding(.bottom, compact ? 8 : 20)
    }
}

struct CommunityBar: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        HStack(spacing: 2) {
            tab("首页", icon: "house", index: 0)
            tab("发现", icon: "safari", index: 1)
            Button { store.requestCompose() } label: {
                Image(systemName: "plus").font(.title2.weight(.medium)).foregroundStyle(Theme.onTint)
                    .frame(width: 54, height: 54).background(Theme.tint, in: Circle())
            }.accessibilityLabel("发布讨论").accessibilityIdentifier("compose").frame(maxWidth: .infinity)
            tab("消息", icon: "bell", index: 2)
            tab("我的", icon: "person", index: 3)
        }.padding(.horizontal, 9).padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 30))
            .shadow(color: .black.opacity(0.07), radius: 12, x: 0, y: 6)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4).background(Theme.canvas)
    }
    private func tab(_ title: String, icon: String, index: Int) -> some View {
        Button { store.selectedTab = index } label: {
            VStack(spacing: 4) {
                Image(systemName: store.selectedTab == index ? icon + ".fill" : icon).font(.system(size: 22, weight: .regular))
                    .frame(width: 52, height: 29)
                    .background(store.selectedTab == index ? Theme.tint.opacity(0.12) : .clear, in: Capsule())
                Text(title).font(.caption2).lineLimit(1)
            }.foregroundStyle(store.selectedTab == index ? Theme.tint : Theme.secondaryText).frame(maxWidth: .infinity, minHeight: 48)
        }.accessibilityIdentifier("tab-\(index)").accessibilityAddTraits(store.selectedTab == index ? [.isSelected] : [])
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

struct CommunityPage: ViewModifier {
    var root = false
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(Theme.canvas)
            .toolbar(root ? .hidden : .visible, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { if root { CommunityBar() } }
    }
}

extension View {
    func communityPage(root: Bool = false) -> some View { modifier(CommunityPage(root: root)) }
}

// Only visible blocks are previewed. Spoilers and quoted content stay closed.
struct TopicPreview: Codable, Equatable {
    var excerpt: String
    var images: [URL]
    var videos: Int
    var files: Int
    init(html: String, imageLimit: Int = 2) {
        self.init(blocks: NativeHTML.parse(html), imageLimit: imageLimit)
    }
    init(blocks: [ContentBlock], imageLimit: Int) {
        excerpt = String(blocks.filter { $0.kind == .text || $0.kind == .heading }.map { String($0.text.characters) }.joined(separator: " ").prefix(180))
        images = Array(blocks.filter { $0.kind == .image }.compactMap(\.url).prefix(imageLimit))
        videos = blocks.filter { $0.kind == .video }.count
        files = blocks.filter { $0.kind == .attachment || $0.kind == .audio }.count
    }
}

struct CommunityThumbnail: View {
    let url: URL
    @EnvironmentObject private var store: AppStore
    @State private var thumbnail: UIImage?
    @AppStorage("blurImages") private var blurImages = false
    var body: some View {
        GeometryReader { geometry in
            Group {
                if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
                else { Rectangle().fill(Theme.tint.opacity(0.08)).overlay { Image(systemName: "photo").foregroundStyle(Theme.secondaryText) } }
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }.blur(radius: blurImages ? 14 : 0).overlay { if blurImages { Image(systemName: "eye.slash").foregroundStyle(Theme.tint).accessibilityLabel("图片已模糊") } }.clipShape(RoundedRectangle(cornerRadius: 10))
            .loadOnce(id: "\(store.accountRevision)|\(url.absoluteString)") {
                thumbnail = nil
                guard url.scheme == "https", let (data, response) = try? await store.api.fetchImage(url, token: store.token),
                      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !Task.isCancelled,
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return }
                thumbnail = UIImage(cgImage: cg)
            }.accessibilityLabel("帖子图片预览")
    }
}
