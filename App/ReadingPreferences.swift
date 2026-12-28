import SwiftUI
import LocalAuthentication

enum ReadingSize: String, CaseIterable, Identifiable {
    case small, standard, large, extraLarge
    var id: String { rawValue }
    var title: String { ["small": "较小", "standard": "标准", "large": "较大", "extraLarge": "特大"][rawValue]! }
    var points: CGFloat { ["small": 15, "standard": 17, "large": 19, "extraLarge": 22][rawValue]! }
}

struct ReadingText: ViewModifier {
    @AppStorage("readingSize") private var size = ReadingSize.standard.rawValue
    @AppStorage("readingSpacing") private var spacing = 5.0
    func body(content: Content) -> some View {
        content.font(.system(size: UIFontMetrics.default.scaledValue(for: (ReadingSize(rawValue: size) ?? .standard).points)))
            .lineSpacing(spacing)
    }
}

@MainActor
final class SessionLock: ObservableObject {
    @Published var locked: Bool
    @Published var authenticating = false
    @Published var error: String?
    init() { locked = UserDefaults.standard.bool(forKey: "biometricLock") }
    func lockIfNeeded() { if UserDefaults.standard.bool(forKey: "biometricLock") { locked = true } }
    func unlock() async {
        guard !authenticating else { return }
        authenticating = true; error = nil
        defer { authenticating = false }
        do {
            let context = LAContext()
            let accepted = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁生如夏花，继续阅读社区内容")
            if accepted { locked = false }
        } catch { self.error = "未能完成验证，请重试，或使用设备密码解锁。" }
    }
    static func authorizeEnabling() async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            throw ForumError.message("请先在系统设置中启用 Face ID 或 Touch ID。")
        }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "启用生如夏花的生物识别解锁") else {
            throw ForumError.message("验证未完成，解锁保护未开启。")
        }
    }
}

struct PrivacyRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var lock = SessionLock()
    @AppStorage("protectScreen") private var protectScreen = false
    @AppStorage("biometricLock") private var biometricLock = false
    @State private var captured = UIScreen.main.isCaptured
    private var covered: Bool { lock.locked || (protectScreen && (scenePhase != .active || captured)) }
    var body: some View {
        ZStack {
            RootView().opacity(covered ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
            if covered {
                Theme.canvas.ignoresSafeArea()
                VStack(spacing: 20) {
                    Image(systemName: lock.locked ? "lock.shield" : "eye.slash").font(.largeTitle).foregroundStyle(Theme.tint)
                    Text("生如夏花").font(.title2.bold())
                    Text(lock.locked ? "验证身份后继续阅读" : "内容已遮挡").foregroundStyle(Theme.secondaryText)
                    if lock.locked && scenePhase == .active {
                        Button { Task { await lock.unlock() } } label: {
                            Label(lock.authenticating ? "正在验证…" : "解锁", systemImage: "faceid").frame(minHeight: 44)
                        }.buttonStyle(.borderedProminent).disabled(lock.authenticating)
                        if let error = lock.error { Text(error).font(.footnote).multilineTextAlignment(.center) }
                    }
                }.padding(28)
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { lock.lockIfNeeded() } }
        .onChange(of: biometricLock) { _, enabled in if !enabled { lock.locked = false } }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in captured = UIScreen.main.isCaptured }
    }
}

struct ReadingSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("readingSize") private var size = ReadingSize.standard.rawValue
    @AppStorage("readingSpacing") private var spacing = 5.0
    @AppStorage("blurImages") private var blurImages = false
    @AppStorage("hideNotificationPreview") private var hideNotifications = false
    @AppStorage("protectScreen") private var protectScreen = false
    @State private var message: String?
    var body: some View {
        Form {
            Section("主题") {
                Picker("外观", selection: $appearance) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }
            }
            Section("正文排版") {
                Picker("正文字号", selection: $size) { ForEach(ReadingSize.allCases) { Text($0.title).tag($0.rawValue) } }.accessibilityIdentifier("reading-size")
                Picker("正文行距", selection: $spacing) { Text("紧凑").tag(2.0); Text("标准").tag(5.0); Text("宽松").tag(9.0) }
                Text("每一次相遇，都值得认真回应。\n字号与行距应用于讨论正文和回复，也会跟随系统辅助字号调整。")
                    .modifier(ReadingText()).padding(.vertical, 12)
            }
            Section("隐私") {
                Toggle("模糊帖子图片", isOn: $blurImages).accessibilityIdentifier("blur-images")
                Text("隐藏缩略图细节，点开后可查看原图。").font(.footnote).foregroundStyle(Theme.secondaryText)
                Toggle("隐藏通知预览", isOn: $hideNotifications)
                Text("在消息列表隐藏发送人、头像和通知内容。").font(.footnote).foregroundStyle(Theme.secondaryText)
                Toggle("后台与录屏保护", isOn: $protectScreen)
                Text("切到后台或检测到录屏、屏幕镜像时遮挡内容。iOS 不允许应用阻止系统截屏。").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            Section {
                Button("清理缓存") {
                    URLCache.shared.removeAllCachedResponses()
                    store.api.session.configuration.urlCache?.removeAllCachedResponses()
                    Task {
                        await store.api.cache.clear()
                        message = "帖子、列表和图片缓存已清理，收藏、历史、草稿和已保存文件不受影响。"
                    }
                }
            }
        }.communityPage().navigationTitle("阅读与隐私").navigationBarTitleDisplayMode(.inline)
            .alert("清理完成", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("好") { message = nil } } message: { Text(message ?? "") }
    }
}
