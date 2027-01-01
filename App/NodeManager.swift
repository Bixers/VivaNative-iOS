import SwiftUI

enum NodeChoice {
    static func pick(_ latency: [Int: Int], current: Int?, failed: Bool = false) -> Int? {
        let valid = latency.filter { $0.value > 0 && (!failed || $0.key != current) }
        guard let best = valid.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { return nil }
        if !failed, let current, let old = valid[current], old - best.value < max(100, old / 5) { return current }
        return best.key
    }
    static func candidates(count: Int, selected: Int, previous: [Int: Int], offset: Int, limit: Int = 5) -> [Int] {
        guard count > 0 else { return [] }
        let rotating = (0..<count).map { ($0 + offset) % count }
        let best = previous.filter { $0.value > 0 && $0.key < count }.sorted { $0.value < $1.value }.prefix(2).map(\.key)
        var indices: [Int] = []
        for i in [selected] + best + rotating where !indices.contains(i) {
            indices.append(i)
            if indices.count == limit { break }
        }
        return indices
    }
}

private final class SubscriptionRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" && request.url?.user == nil ? request : nil)
    }
}

enum SubscriptionImport {
    static func load(_ input: String, fetch: (URLRequest) async throws -> String = download) async throws -> NetworkProfile {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("https://") && !text.contains("\n") else {
            return NetworkProfile(nodes: try ForumNode.parse(text), enabled: true)
        }
        guard let url = URL(string: text), url.host != nil, url.user == nil, url.password == nil else { throw NetworkIssue.invalid }
        // Some providers reserve VLESS for the Meta profile. A generic
        // Clash request can succeed with just legacy Shadowsocks entries.
        for agent in ["Clash.Meta/1.19.0", "VivaNative/1.2 (Clash; iOS)"] {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue(agent, forHTTPHeaderField: "User-Agent")
            let body = try await fetch(request)
            try Task.checkCancellation()
            if let nodes = try? ForumNode.parse(body) {
                return NetworkProfile(source: text, nodes: nodes, enabled: true)
            }
        }
        throw NetworkIssue.invalid
    }

    private static func download(_ request: URLRequest) async throws -> String {
        let route = ForumNetwork.shared.current
        defer { withExtendedLifetime(route) {} }
        let config = route.blocked ? URLSessionConfiguration.ephemeral : route.configuration()
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: SubscriptionRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= 4_194_304 else { throw NetworkIssue.fetch }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 4_194_304 else { throw NetworkIssue.fetch }
                data.append(byte)
            }
            guard let string = String(data: data, encoding: .utf8) else { throw NetworkIssue.invalid }
            return string
        } catch { throw NetworkIssue.fetch }
    }
}

@MainActor
final class NodeManager: ObservableObject {
    static let shared = NodeManager()
    @Published private(set) var profile = NetworkProfile()
    @Published private(set) var latency: [Int: Int] = [:]
    @Published private(set) var working = false
    @Published private(set) var message: String?
    @Published private(set) var warning: String?
    @Published private(set) var revision = 0
    @Published private(set) var usingMain = false
    private var restoreTask: Task<Void, Never>?
    private var lastCheck = Date.distantPast
    private var lastRefresh = Date.distantPast
    private var offset = 0
    private var recovery: Task<Void, Never>?
    private var epoch = UUID()
    private var backgrounded = false
    private var importing: Task<NetworkProfile, Error>?
    private let testing: Bool
    #if DEBUG
    var mirrorOnline = true
    var testScores: [Int: Int] = [:]
    init(testScores: [Int: Int]) {
        testing = true
        self.testScores = testScores
    }
    #endif
    var automatic: Bool { !backgrounded && profile.enabled && profile.automatic && profile.nodes.count > 1 }
    var status: String {
        if backgrounded { return "后台已断开" }
        guard usingMain, let active = profile.active else { return "备用站直连" }
        return "主站代理 · " + active.name
    }

    func fallback(after original: ForumRoute) throws -> ForumRoute {
        try Task.checkCancellation()
        guard !backgrounded else { throw CancellationError() }
        let current = ForumNetwork.shared.current
        if current.tunnel != nil { return current }
        guard current === original, !original.blocked else { throw CancellationError() }
        guard let node = profile.active else {
            throw ForumError.message("备用站暂时无法直连。请在「我的 → 设置 → 网络设置」导入并启用 VLESS 节点，以便切换到主站。")
        }
        let next = ForumRoute(tunnel: try ForumTunnel(node: node))
        ForumNetwork.shared.install(next)
        usingMain = true
        lastCheck = .distantPast
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(180)) } catch { return }
                guard let self, self.usingMain, !self.backgrounded else { return }
                await self.retryMirror()
            }
        }
        return next
    }

    func retryMirror() async {
        guard usingMain, !backgrounded else { return }
        let old = ForumNetwork.shared.current
        let direct = ForumRoute()
        let available = await probe(direct)
        guard !Task.isCancelled, !backgrounded, usingMain, old === ForumNetwork.shared.current else { return }
        if available {
            ForumNetwork.shared.install(direct)
            usingMain = false
            restoreTask?.cancel()
            epoch = UUID()
            warning = nil
            message = "备用站已恢复直连。"
        } else { message = "备用站暂时无法连接，继续使用主站代理。" }
    }

    private func probe(_ direct: ForumRoute) async -> Bool {
        #if DEBUG
        if testing { return mirrorOnline }
        #endif
        return await direct.mirrorAvailable()
    }

    func routeForTransfer() async throws -> ForumRoute {
        try Task.checkCancellation()
        guard !backgrounded else { throw CancellationError() }
        let first = ForumNetwork.shared.current
        if first.tunnel == nil, profile.active != nil {
            let available = await probe(first)
            try Task.checkCancellation()
            if !available { return try fallback(after: first) }
        }
        guard !backgrounded else { throw CancellationError() }
        return ForumNetwork.shared.current
    }

    private init() {
        #if DEBUG
        testing = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        testing = false
        #endif
        guard !testing else { return }
        do {
            profile = try NetworkVault.read()
        } catch {
            warning = error.localizedDescription
        }
    }

    func disconnectForBackground() {
        guard !backgrounded else { return }
        backgrounded = true
        epoch = UUID()
        importing?.cancel()
        recovery?.cancel()
        if working { message = nil }
        restoreTask?.cancel()
        usingMain = false
        if profile.enabled {
            let old = ForumNetwork.shared.current
            ForumNetwork.shared.install(ForumRoute(blocked: true))
            old.api.invalidateAndCancel()
            old.images.invalidateAndCancel()
        }
        VivaSetActive(0)
    }

    @discardableResult func reconnectForForeground() -> Bool {
        guard backgrounded else { return false }
        backgrounded = false
        VivaSetActive(1)
        lastCheck = .distantPast
        ForumNetwork.shared.install(ForumRoute())
        usingMain = false
        return true
    }

    @discardableResult private func commit(_ next: NetworkProfile, force: Bool = false) -> Bool {
        guard !backgrounded else { return false }
        do {
            let needsRoute = force || next.active != profile.active || ForumNetwork.shared.current.blocked
            let selected = usingMain ? next.active : nil
            let route = needsRoute ? ForumRoute(tunnel: try selected.map { try ForumTunnel(node: $0) }) : nil
            if !testing { try NetworkVault.save(next) }
            if let route {
                ForumNetwork.shared.install(route)
                usingMain = route.tunnel != nil
                if !usingMain { restoreTask?.cancel() }
                revision += 1
            }
            profile = next
            warning = nil
            epoch = UUID()
            return true
        } catch { warning = error.localizedDescription; return false }
    }
    func setEnabled(_ value: Bool) {
        var p = profile
        p.enabled = value
        if commit(p) { message = nil; lastCheck = .distantPast }
    }
    func setAutomatic(_ value: Bool) {
        var p = profile
        p.automatic = value
        if commit(p) {
            lastCheck = .distantPast
            message = nil
            if usingMain && automatic { Task { await self.check(all: false) } }
        }
    }
    func select(_ index: Int) {
        guard profile.nodes.indices.contains(index) else { return }
        var p = profile
        p.selected = index; p.automatic = false; p.enabled = true
        if commit(p, force: true) { message = "已固定主站代理节点。" }
    }
    func clear() {
        if commit(NetworkProfile(), force: true) { latency = [:]; message = nil; offset = 0 }
    }
    func importNodes(_ input: String, refresh: Bool = false) async {
        guard !backgrounded, !working else { return }
        working = true; warning = nil; message = "正在读取订阅…"
        let id = epoch
        defer { working = false; importing = nil }
        do {
            let task = Task { try await SubscriptionImport.load(input) }
            importing = task
            var next = try await task.value
            guard epoch == id else { return }
            if refresh {
                next.automatic = profile.automatic; next.enabled = profile.enabled
                if profile.nodes.indices.contains(profile.selected),
                   let found = next.nodes.firstIndex(of: profile.nodes[profile.selected]) ??
                       next.nodes.firstIndex(where: { $0.name == profile.nodes[profile.selected].name }) {
                    next.selected = found
                } else if !profile.automatic {
                    throw NetworkIssue.unavailable
                }
            }
            var scores: [Int: Int] = [:]
            if next.enabled && next.automatic && (usingMain || !refresh) {
                message = "正在测试论坛连接…"
                let candidates = NodeChoice.candidates(count: next.nodes.count, selected: next.selected, previous: [:], offset: 0, limit: 10)
                scores = await measure(next.nodes, indices: Array(candidates.prefix(5)))
                guard epoch == id else { return }
                if candidates.count > 5 && !scores.values.contains(where: { $0 > 0 }) {
                    message = "首批节点未连通，正在尝试其他节点…"
                    let more = await measure(next.nodes, indices: Array(candidates.dropFirst(5)))
                    scores.merge(more) { _, b in b }
                }
                guard epoch == id else { return }
                if let winner = NodeChoice.pick(scores, current: nil) { next.selected = winner }
                else if profile.active != nil { throw NetworkIssue.unavailable }
            }
            guard commit(next, force: true) else { message = nil; return }
            latency = scores; offset = scores.count; lastCheck = .distantPast
            message = "已导入 \(next.nodes.count) 个 VLESS 节点。"
            if !scores.isEmpty && !scores.values.contains(where: { $0 > 0 }) {
                warning = "已保存节点，但暂时无法访问论坛。可测试全部节点或手动选择。"
            }
        } catch { if epoch == id { warning = error.localizedDescription; message = nil } }
    }
    func refreshIfDue() async {
        guard profile.enabled, let source = profile.source, Date().timeIntervalSince(profile.updated) > 86400,
              Date().timeIntervalSince(lastRefresh) > 3600, !working else { return }
        lastRefresh = Date()
        await importNodes(source, refresh: true)
    }
    func recover(_ original: ForumRoute, failed: Bool) async {
        guard usingMain, automatic, !Task.isCancelled, original === ForumNetwork.shared.current else { return }
        if let recovery { await recovery.value; return }
        guard !working, Date().timeIntervalSince(lastCheck) >= (failed ? 8 : 45) else { return }
        let task = Task { await self.check(all: false, failed: failed) }
        recovery = task
        await task.value
        recovery = nil
    }
    func check(all: Bool = true, failed: Bool = false) async {
        guard !backgrounded, !working, !profile.nodes.isEmpty else { return }
        working = true
        defer { working = false }
        let id = epoch
        let list = profile.nodes
        let current = profile.selected
        let indices = all ? Array(list.indices) : NodeChoice.candidates(count: list.count, selected: current, previous: latency, offset: offset, limit: 10)
        message = "正在测试论坛连接…"
        var scores: [Int: Int] = [:]
        for start in stride(from: 0, to: indices.count, by: 5) {
            guard !Task.isCancelled, epoch == id else { return }
            let batch = Array(indices[start..<min(start + 5, indices.count)])
            let result = await measure(list, indices: batch)
            guard epoch == id else { return }
            scores.merge(result) { _, b in b }
            latency.merge(result) { _, b in b }
            message = "已测试 \(scores.count) / \(indices.count)"
            if !all && scores.contains(where: { $0.key != current && $0.value > 0 }) { break }
        }
        if !all { offset = ((indices[scores.count - 1]) + 1) % list.count }
        lastCheck = Date()
        guard let winner = NodeChoice.pick(scores, current: all ? nil : current, failed: failed) else {
            warning = NetworkIssue.unavailable.localizedDescription; message = nil; return
        }
        warning = nil
        if automatic && current != winner {
            var next = profile; next.selected = winner
            if commit(next) { message = "已自动切换至 \(list[winner].name) · \(scores[winner]!) ms" }
        } else { message = "测速完成，\(scores.values.filter { $0 > 0 }.count) 个节点可用。" }
    }
    private func measure(_ list: [ForumNode], indices: [Int]) async -> [Int: Int] {
        #if DEBUG
        if testing {
            return Dictionary(uniqueKeysWithValues: indices.map { ($0, testScores[$0] ?? ($0 == 0 ? 820 : 160)) })
        }
        #endif
        return await withTaskGroup(of: (Int, Int).self) { group in
            for i in indices {
                let node = list[i]
                group.addTask {
                    let ms: Int = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .utility).async {
                            continuation.resume(returning: node.profile.withCString { Int(VivaProbe($0)) })
                        }
                    }
                    return (i, ms)
                }
            }
            var values: [Int: Int] = [:]
            for await (index, duration) in group { values[index] = duration }
            return values
        }
    }
}
