import SwiftUI
import Security

enum SessionKeychain {
    static let service = "local.bixer.VivaNative.session"
    static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "forum"] }
    static func read() -> LoginSession? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(LoginSession.self, from: data)
    }
    static func save(_ value: LoginSession) throws {
        let data = try JSONEncoder().encode(value)
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw ForumError.message("无法安全保存登录状态，请重试。") }
        } else if status != errSecSuccess { throw ForumError.message("无法更新登录状态，请重试。") }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}

@MainActor
final class AppStore: ObservableObject {
    let api: ForumAPI
    @Published var session: LoginSession?
    @Published var user: Resource?
    @Published var forum: Resource?
    @Published var tags: [Resource] = []
    @Published var bookmarks: [Topic] = []
    @Published var showLogin = false
    @Published var accountRevision = 0
    @Published var lastError: String?
    @Published var selectedTab = 0
    @Published var pendingTopicID: String?
    @Published var pendingPostNumber: Int?
    @Published var showComposer = false
    @Published var composeAfterLogin = false
    @Published var feedRevision = 0
    @Published var history: [Topic] = []
    func requestCompose() {
        if session == nil { composeAfterLogin = true; showLogin = true }
        else { showComposer = true }
    }
    func remember(_ topic: Topic) {
        history.removeAll { $0.id == topic.id }; history.insert(topic, at: 0)
        history = Array(history.prefix(100)); saveHistory()
    }
    func clearHistory() { history = []; saveHistory() }
    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: "history.\(owner)") }
    }
    private let defaults: UserDefaults
    var token: String? { session?.token }
    var owner: String { session.map { String($0.userId) } ?? "guest" }
    var bookmarkKey: String { "bookmarks.\(owner)" }
    init(api: ForumAPI = ForumAPI(), defaults: UserDefaults = .standard, restoreSession: Bool = true) {
        self.api = api; self.defaults = defaults
        session = restoreSession ? SessionKeychain.read() : nil
        loadBookmarks()
    }
    func refreshForum() async {
        let snapshot = session
        if user?.id != snapshot.map({ String($0.userId) }) { user = nil }
        do {
            let doc = try await api.document("", token: snapshot?.token)
            let tagDocument = try await api.document("tags", token: snapshot?.token)
            let account: Resource?
            if let snapshot { account = try await api.member(id: String(snapshot.userId), token: snapshot.token) }
            else { account = nil }
            guard snapshot == session else { return }
            forum = doc.data.first
            tags = tagDocument.data.filter { $0.type == "tags" }.sorted {
                if $0.flag("isPrimary") != $1.flag("isPrimary") { return $0.flag("isPrimary") }
                return $0.count("position") < $1.count("position")
            }
            user = account
            lastError = nil
        } catch { if snapshot == session { lastError = error.localizedDescription } }
    }
    func login(identification: String, password: String) async throws {
        let result = try await api.login(identification.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        try SessionKeychain.save(result)
        session = result; user = nil; accountRevision += 1; loadBookmarks()
        await refreshForum()
    }
    func logout() {
        Task { await api.cache.clear() }
        VideoLibrary.shared.cancelAll()
        SessionKeychain.clear(); session = nil; user = nil; forum = nil; tags = []
        accountRevision += 1; loadBookmarks()
        // Explicitly ends this device's local session. No unsupported revoke endpoint is guessed.
    }
    func loadBookmarks() {
        history = defaults.data(forKey: "history.\(owner)").flatMap { try? JSONDecoder().decode([Topic].self, from: $0) } ?? []
        bookmarks = defaults.data(forKey: bookmarkKey).flatMap { try? JSONDecoder().decode([Topic].self, from: $0) } ?? []
    }
    func toggleBookmark(_ topic: Topic) {
        if bookmarks.contains(where: { $0.id == topic.id }) { bookmarks.removeAll { $0.id == topic.id } }
        else { bookmarks.insert(topic, at: 0) }
        if let data = try? JSONEncoder().encode(bookmarks) { defaults.set(data, forKey: bookmarkKey) }
    }
    func draftKey(_ id: String?) -> String { "draft.\(owner).\(id ?? "new")" }
    func draft(_ id: String?) -> String { defaults.string(forKey: draftKey(id)) ?? "" }
    func saveDraft(_ value: String, id: String?) { defaults.set(value, forKey: draftKey(id)) }
    func pollDraft() -> PollDraft? { defaults.data(forKey: "draftPoll.\(owner)").flatMap { try? JSONDecoder().decode(PollDraft.self, from: $0) } }
    func savePollDraft(_ poll: PollDraft?) { if let poll, let data = try? JSONEncoder().encode(poll) { defaults.set(data, forKey: "draftPoll.\(owner)") } else { defaults.removeObject(forKey: "draftPoll.\(owner)") } }
    func savedTitle() -> String { defaults.string(forKey: "draftTitle.\(owner)") ?? "" }
    func saveTitle(_ value: String) { defaults.set(value, forKey: "draftTitle.\(owner)") }
}

enum Theme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let secondaryText = adaptive(0x626973, 0x98A2AE)
    static let errorText = adaptive(0xAC4542, 0xE38A86)
    static let tint = adaptive(0x4D698E, 0x8EA8CA)
    static let brandSoft = adaptive(0xE6ECF3, 0x253240)
    static let accent = adaptive(0xE87978, 0xF29A95)
    static let divider = adaptive(0xE6E1DB, 0x28313A)
}

@main
struct VivaNativeApp: App {
    @StateObject private var store: AppStore
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var phase
    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            for key in ["appearance", "readingSize", "readingSpacing", "blurImages", "hideNotificationPreview", "protectScreen", "biometricLock"] { UserDefaults.standard.removeObject(forKey: key) }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureProtocol.self]
            let defaults = UserDefaults(suiteName: "VivaNative.UITests")!
            defaults.removePersistentDomain(forName: "VivaNative.UITests")
            _store = StateObject(wrappedValue: AppStore(api: ForumAPI(session: URLSession(configuration: config)), defaults: defaults, restoreSession: false))
            return
        }
        #endif
        _ = NodeManager.shared
        _store = StateObject(wrappedValue: AppStore())
    }
    var body: some Scene {
        WindowGroup {
            PrivacyRoot().environmentObject(store).tint(Theme.tint)
                .preferredColorScheme(testAppearance)
                .onOpenURL { url in
                    if let destination = ForumLink.destination(url) { store.pendingPostNumber = destination.number; store.pendingTopicID = destination.discussion }
                }
                .onChange(of: phase, initial: true) { _, state in
                    if state == .background {
                        VideoLibrary.shared.cancelAll()
                        NodeManager.shared.disconnectForBackground()
                    } else if state == .active {
                        if NodeManager.shared.reconnectForForeground() {
                            if store.lastError != nil { store.feedRevision += 1 }
                            Task { await store.refreshForum() }
                        }
                        Task { await NodeManager.shared.refreshIfDue() }
                    }
                }
                .task(id: store.accountRevision) { await store.refreshForum() }
        }
    }
    private var testAppearance: ColorScheme? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--dark") { return .dark }
        #endif
        return appearance == "dark" ? .dark : (appearance == "light" ? .light : nil)
    }
}
