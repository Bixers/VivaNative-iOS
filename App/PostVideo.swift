import SwiftUI
import AVKit

struct PostVideo: View {
    let source: VideoSource
    @EnvironmentObject private var store: AppStore
    @Environment(\.forumPostID) private var postID
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var library = VideoLibrary.shared
    @State private var player: AVPlayer?
    @State private var stream: VideoStream?
    @State private var error: String?
    @State private var preparing = false
    @State private var loadingTask: Task<Void, Never>?
    @State private var export: URL?
    @State private var isExporting = false
    private var key: String { source.key(owner: store.owner) }
    private var copy: SavedVideo? { library.entries.first { $0.id == key && $0.owner == store.owner } }
    private var needsLogin: Bool { source.attachmentID != nil && store.token == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if source.attachmentID != nil {
                HStack(spacing: 8) {
                    Image(systemName: "film").foregroundStyle(Theme.tint)
                    Text(source.title).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !source.fileSize.isEmpty {
                        Text(source.fileSize).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            if let player, let item = player.currentItem {
                VideoPlayer(player: player).aspectRatio(16/9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("inline-video")
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { state in
                        if state == .failed && player === self.player { failPlayback() }
                    }
            } else {
                Button {
                    if needsLogin { store.showLogin = true; return }
                    play(copy?.url)
                } label: {
                    VStack(spacing: 10) {
                        if preparing { ProgressView().tint(.white) }
                        else { Image(systemName: "play.circle.fill").font(.system(size: 42)) }
                        Text(preparing ? "正在连接…" : (needsLogin ? "登录后在线播放" : (copy == nil ? "在线播放" : "本地播放"))).font(.subheadline.bold())
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 152)
                    .background(Color(red: 0.13, green: 0.18, blue: 0.25), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).disabled(preparing).accessibilityIdentifier("video-play")
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.errorText) }
            if let value = library.progress[key] {
                if value > 0 { ProgressView(value: min(value, 1)) } else { ProgressView("正在下载…") }
                Button("取消下载") { library.cancel(key) }.frame(minHeight: 44)
            } else if let copy {
                HStack {
                    Label("已下载", systemImage: "checkmark.circle").font(.subheadline)
                    Spacer()
                    if !copy.hls {
                        Button("保存到文件") { export = copy.url; isExporting = true }.frame(minHeight: 44)
                    }
                }
            } else {
                Button {
                    if needsLogin { store.showLogin = true }
                    else { library.start(source, postID: postID, owner: store.owner, token: store.token) }
                } label: {
                    Label(needsLogin ? "登录后下载视频" : (source.ext == "m3u8" ? "下载供离线观看" : "下载视频"), systemImage: "arrow.down.circle")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("video-download")
            }
            if let message = library.errors[key] { Text(message).font(.footnote).foregroundStyle(Theme.errorText) }
        }.buttonStyle(.borderless)
        .sheet(isPresented: $isExporting) { if let export { FileExportPicker(url: export, lifetime: DownloadLifetime()) } }
        .onDisappear { stop() }
        .onChange(of: store.owner) { _, _ in stop(); isExporting = false; export = nil }
        .onChange(of: phase) { _, state in if state == .background { stop() } }
    }

    private func stop() {
        loadingTask?.cancel()
        player?.pause()
        player = nil
        stream = nil
        preparing = false
    }
    private func failPlayback() {
        stop()
        error = "视频无法播放，请检查网络和登录状态。格式不受支持时可先下载，再用其他播放器打开。"
    }
    private func play(_ local: URL?) {
        error = nil
        preparing = true
        let owner = store.owner
        loadingTask = Task {
            defer { preparing = false }
            do {
                let target: URL
                if let local { target = local }
                else {
                    let opened = try await source.open(postID: postID, token: store.token)
                    try Task.checkCancellation()
                    guard owner == store.owner else { return }
                    stream = opened
                    target = opened.url
                }
                let asset = AVURLAsset(url: target)
                let playable = try await asset.load(.isPlayable)
                try Task.checkCancellation()
                guard owner == store.owner else { return }
                guard playable else { failPlayback(); return }
                let next = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                player = next
                next.play()
            } catch {
                if !Task.isCancelled { failPlayback() }
            }
        }
    }
}

struct VideoLibraryView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var library = VideoLibrary.shared
    @State private var selected: SavedVideo?
    @State private var deletion: SavedVideo?
    @State private var input = ""
    @State private var source: VideoSource?
    @State private var external: URL?
    @State private var message: String?
    @FocusState private var editing: Bool
    private var saved: [SavedVideo] { library.entries.filter { $0.owner == store.owner } }

    var body: some View {
        List {
            Section {
                TextField("视频链接或 Safari 分享结果", text: $input)
                    .focused($editing).keyboardType(.URL).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().privacySensitive()
                Button("打开视频链接") { readInput() }.disabled(input.isEmpty)
                if let external {
                    Link("用 Safari 打开网页", destination: external)
                }
                if let message { Text(message).foregroundStyle(Theme.secondaryText).font(.footnote) }
            } header: { Text("从链接播放") } footer: {
                Text("网页视频请先在 Safari 打开具体视频并播放，再点分享 → 复制视频到生如夏花。回到这里粘贴并打开。")
            }
            if let source { Section { PostVideo(source: source).id(source) } }
            Section("已下载") {
                if saved.isEmpty { Text("暂无下载的视频").foregroundStyle(Theme.secondaryText) }
                ForEach(saved) { video in
                    Button { selected = video } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Theme.tint)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(video.name).lineLimit(2)
                                Text(video.created, style: .date).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }.frame(minHeight: 50)
                    }.buttonStyle(.plain)
                    .swipeActions {
                        Button("删除", role: .destructive) { deletion = video }
                    }
                }
            }
        }
        .communityPage().navigationTitle("视频与下载").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selected) { video in OfflinePlayer(video: video) }
        .confirmationDialog("删除本机的这段视频？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })) {
            if let deletion { Button("删除视频", role: .destructive) { library.remove(deletion) } }
        }
    }

    private func readInput() {
        editing = false
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = ""; source = nil; message = nil; external = nil
        if let result = VideoSource.sharedClip(raw) { source = result; return }
        guard let url = VideoSource.mediaURL(raw), raw.lowercased().hasPrefix("https://") else {
            message = "没有识别到有效的 HTTPS 视频链接。"; return
        }
        if VideoSource.isVideo(url) { source = VideoSource(url: url) }
        else {
            external = url
            message = "这是网页地址。请打开具体视频后，通过 Safari 的分享菜单复制视频地址。"
        }
    }
}

struct OfflinePlayer: View {
    let video: SavedVideo
    @State private var player: AVPlayer?
    @State private var exporting = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                if let player { VideoPlayer(player: player) }
                if !video.hls { Button("保存到文件") { exporting = true }.frame(minHeight: 44) }
            }
            .navigationTitle(video.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { player = AVPlayer(url: video.url); player?.play() }
            .onDisappear { player?.pause() }
            .sheet(isPresented: $exporting) { FileExportPicker(url: video.url, lifetime: DownloadLifetime()) }
        }
    }
}
