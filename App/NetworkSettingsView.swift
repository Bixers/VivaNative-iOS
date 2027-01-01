import SwiftUI

struct NetworkSettingsLabel: View {
    @ObservedObject private var manager = NodeManager.shared
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text("网络设置")
                Text(manager.status).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
            }
        } icon: { Image(systemName: "network") }
    }
}

struct NetworkSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var manager = NodeManager.shared
    @State private var input = ""
    @State private var deleting = false
    @State private var replacing = false
    @FocusState private var editing: Bool
    private var profile: NetworkProfile { manager.profile }
    var body: some View {
        Form {
            Section {
                LabeledContent("当前连接") {
                    Text(manager.usingMain ? "主站 · 应用内代理" : "备用站 · 直连")
                        .foregroundStyle(Theme.tint).accessibilityIdentifier("forum-route")
                }
                LabeledContent("论坛地址", value: manager.usingMain ? ForumSite.main.rawValue : ForumSite.mirror.rawValue)
                if manager.usingMain {
                    Button("重新尝试直连") { Task { await manager.retryMirror() } }
                }
            } footer: {
                Text(manager.usingMain ? "每 3 分钟检查一次备用站，恢复后自动直连。" : "优先直连备用站。启用主站备用代理后，备用站无法访问时自动切换到主站。")
            }
            if !profile.nodes.isEmpty {
                Section {
                    Toggle("主站备用代理", isOn: Binding(get: { profile.enabled }, set: manager.setEnabled))
                        .accessibilityIdentifier("proxy-enabled")
                    if profile.enabled {
                        Toggle("自动切换节点", isOn: Binding(get: { profile.automatic }, set: manager.setAutomatic))
                            .accessibilityIdentifier("proxy-auto")
                        LabeledContent("主站节点") {
                            Text(profile.active?.name ?? "未选择").multilineTextAlignment(.trailing).foregroundStyle(Theme.tint)
                        }
                    }
                } footer: {
                    if profile.enabled { Text("切到后台自动断开代理。上传、下载时请保持 App 在前台。") }
                    if profile.nodes.count == 1 { Text("当前只有一个节点。导入含多个 VLESS 节点的订阅后即可自动切换。") }
                    else if profile.enabled && profile.automatic {
                        Text("使用代理时，论坛或图片加载超过 4 秒，或连接失败时，自动比较候选节点。正在发布的内容不会重复提交。")
                    } else { Text("代理只作用于本 App。可随时重新开启自动切换。") }
                }
            }
            if manager.working || manager.warning != nil || manager.message != nil {
                Section {
                    if let message = manager.message {
                        HStack { if manager.working { ProgressView() }; Text(message).font(.subheadline) }
                    }
                    if let warning = manager.warning { Text(warning).foregroundStyle(Theme.errorText).font(.subheadline) }
                }
            }
            if !profile.nodes.isEmpty {
                Section {
                    Button { Task { await manager.check() } } label: {
                        Label("测试全部节点", systemImage: "speedometer").frame(minHeight: 44)
                    }.accessibilityIdentifier("test-nodes")
                    ForEach(profile.nodes.indices, id: \.self) { index in
                        Button { manager.select(index) } label: { nodeRow(index) }
                            .accessibilityIdentifier("network-node-\(index)")
                    }
                } header: { Text("VLESS 节点 · \(profile.nodes.count)") }
                footer: { Text("耗时包含访问论坛的往返时间。点按节点可固定使用它。") }
            }
            Section {
                if let source = profile.source {
                    LabeledContent("上次更新") { Text(profile.updated, style: .relative) }
                    Button { Task { await manager.importNodes(source, refresh: true) } } label: { Label("更新订阅", systemImage: "arrow.clockwise") }
                }
                SecureField("HTTPS 订阅链接或 vless:// 节点", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .focused($editing).privacySensitive().accessibilityIdentifier("subscription-input")
                Button { editing = false; if profile.nodes.isEmpty { submit() } else { replacing = true } } label: {
                    Label(profile.nodes.isEmpty ? "导入并启用备用代理" : "替换订阅", systemImage: "square.and.arrow.down")
                        .frame(minHeight: 44)
                }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("import-nodes")
                #if DEBUG
                if profile.nodes.isEmpty && ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                    Button("导入测试订阅") {
                        input = ["示例节点 A", "示例节点 B"].enumerated().map {
                            "vless://123e4567-e89b-42d3-a456-426614174000@node\($0.offset).example:443?type=ws&security=tls#" + ($0.element.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "")
                        }.joined(separator: "\n")
                        submit()
                    }.accessibilityIdentifier("import-fixture")
                }
                #endif
            } header: { Text("导入订阅") }
            footer: {
                Text("支持常见的 Base64、Clash YAML 订阅和单个 VLESS 链接。仅保留支持的节点。链接与节点配置保存在本机钥匙串中，启用后每天在打开 App 时检查更新。")
            }
            if !profile.nodes.isEmpty || ForumNetwork.shared.current.blocked {
                Button("移除订阅与节点", role: .destructive) { deleting = true }
            }
        }
        .disabled(manager.working)
        .communityPage().navigationTitle("网络设置").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: manager.revision) { _, _ in
            store.feedRevision += 1
            Task { await store.refreshForum() }
        }
        .confirmationDialog("移除本机保存的订阅和节点，并关闭应用内代理？", isPresented: $deleting, titleVisibility: .visible) {
            Button("确认移除", role: .destructive) { manager.clear() }
        }
        .confirmationDialog("导入后将替换当前节点列表并启用自动选择。", isPresented: $replacing, titleVisibility: .visible) {
            Button("确认替换") { submit() }
        }
    }
    private func nodeRow(_ index: Int) -> some View {
        let node = profile.nodes[index]
        let selected = index == profile.selected && profile.enabled
        return HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Theme.tint : Theme.secondaryText)
            VStack(alignment: .leading, spacing: 5) {
                Text(node.name).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Text(node.detail).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            if let duration = manager.latency[index] {
                Text(duration > 0 ? "\(duration) ms" : "未连通").font(.subheadline.monospacedDigit())
                    .foregroundStyle(duration > 0 ? Theme.tint : Theme.errorText)
            }
        }.frame(minHeight: 48).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func submit() {
        let value = input
        input = ""
        Task { await manager.importNodes(value) }
    }
}

struct ForumImage<Content: View>: View {
    let url: URL?
    let content: (AsyncImagePhase) -> Content
    @EnvironmentObject private var store: AppStore
    @State private var phase: AsyncImagePhase = .empty
    init(url: URL?, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url; self.content = content
    }
    var body: some View {
        content(phase).loadOnce(id: "\(store.accountRevision)|\(url?.absoluteString ?? "")") {
            phase = .empty
            guard let url, url.scheme == "https" else { phase = .failure(URLError(.badURL)); return }
            do {
                let (data, response) = try await store.api.fetchImage(url, token: store.token)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let image = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
                phase = .success(Image(uiImage: image))
            } catch { if !Task.isCancelled { phase = .failure(error) } }
        }
    }
}
