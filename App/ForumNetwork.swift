import Foundation
import Network
import Security

struct ForumNode: Codable, Equatable, Sendable {
    let name: String
    let detail: String
    let profile: String
    enum CodingKeys: String, CodingKey { case name = "Name", detail = "Detail", profile = "Profile" }
    static func parse(_ text: String) throws -> [ForumNode] {
        guard text.utf8.count <= 4_194_304, !text.utf8.contains(0),
              let raw = text.withCString({ VivaParse($0) }) else { throw NetworkIssue.invalid }
        defer { free(raw) }
        guard let list = try? JSONDecoder().decode([ForumNode].self, from: Data(String(cString: raw).utf8)),
              !list.isEmpty else { throw NetworkIssue.invalid }
        return list
    }
}

enum NetworkIssue: LocalizedError {
    case invalid, fetch, save, start, unavailable
    var errorDescription: String? {
        switch self {
        case .invalid: return "没有识别到可用的 VLESS 节点。请检查订阅格式、传输方式和安全参数。"
        case .fetch: return "无法读取订阅。请确认链接有效且当前网络可访问，或先导入单个 VLESS 节点。"
        case .save: return "无法访问本机钥匙串。请解锁设备后重试。"
        case .start: return "节点启动失败，请选择其他节点或更新订阅。"
        case .unavailable: return "暂时没有节点能访问论坛。已保留当前设置，请稍后重测。"
        }
    }
}

struct NetworkProfile: Codable {
    var source: String?
    var nodes: [ForumNode] = []
    var selected = 0
    var automatic = true
    var enabled = false
    var updated = Date()
    var active: ForumNode? { enabled && nodes.indices.contains(selected) ? nodes[selected] : nil }
}

enum NetworkVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.bixer.VivaNative.network", kSecAttrAccount as String: "vless"]
    }
    static func read() throws -> NetworkProfile {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return NetworkProfile() }
        guard status == errSecSuccess, let data = item as? Data,
              let value = try? JSONDecoder().decode(NetworkProfile.self, from: data),
              !value.enabled || value.active != nil else { throw NetworkIssue.save }
        return value
    }
    static func save(_ profile: NetworkProfile) throws {
        if profile.nodes.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw NetworkIssue.save }
            return
        }
        let data = try JSONEncoder().encode(profile)
        let attributes = [kSecValueData as String: data] as [String: Any]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NetworkIssue.save }
    }
}

final class ForumTunnel: @unchecked Sendable {
    let port: Int32
    let password: String
    init(node: ForumNode) throws {
        let secret = UUID().uuidString
        password = secret
        port = node.profile.withCString { raw in secret.withCString { VivaStart(raw, $0) } }
        guard port > 0 else { throw NetworkIssue.start }
    }
    deinit {
        let endpoint = port
        let key = password
        if endpoint > 0 { DispatchQueue.global().async { key.withCString { VivaStop(endpoint, $0) } } }
    }
    func media(_ url: URL) -> URL? {
        guard let raw = url.absoluteString.withCString({ VivaMediaURL(port, password, $0) }) else { return nil }
        defer { free(raw) }
        let value = String(cString: raw)
        return value.isEmpty ? nil : URL(string: value)
    }
}

// A route is retained for the lifetime of its request. Switching completely
// replaces the session pool, without replaying uploads or interrupting a stream.
final class ForumRoute: @unchecked Sendable {
    let tunnel: ForumTunnel?
    let blocked: Bool
    let api: URLSession
    let images: URLSession
    init(tunnel: ForumTunnel? = nil, blocked: Bool = false) {
        self.tunnel = tunnel
        self.blocked = blocked
        let config = Self.configuration(tunnel, blocked)
        config.timeoutIntervalForRequest = 30
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        api = URLSession(configuration: config, delegate: OriginGuard(), delegateQueue: nil)
        images = URLSession(configuration: config)
    }
    deinit { api.finishTasksAndInvalidate(); images.finishTasksAndInvalidate() }
    func configuration() -> URLSessionConfiguration { Self.configuration(tunnel, blocked) }
    private static func configuration(_ tunnel: ForumTunnel?, _ blocked: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        if let tunnel {
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(tunnel.port))!))
            proxy.allowFailover = false
            proxy.applyCredential(username: "viva", password: tunnel.password)
            config.proxyConfigurations = [proxy]
        } else if blocked {
            config.protocolClasses = [BlockedConnection.self]
        }
        return config
    }
    func playbackURL(_ url: URL) -> URL? {
        if let tunnel { return tunnel.media(site.resolve(url)) }
        return blocked ? nil : site.resolve(url)
    }
}
private final class BlockedConnection: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: NetworkIssue.start) }
    override func stopLoading() {}
}

final class ForumNetwork: @unchecked Sendable {
    static let shared = ForumNetwork()
    private let lock = NSLock()
    private var route = ForumRoute()
    var current: ForumRoute { lock.withLock { route } }
    func install(_ next: ForumRoute) { lock.withLock { route = next } }

    // A slow GET can trigger a shared probe. A response that arrives during
    // the probe must be returned immediately, without waiting on other nodes.
    func read(_ request: URLRequest, image: Bool = false) async throws -> (Data, URLResponse) {
        let manager = await NodeManager.shared
        guard request.httpMethod == "GET" else { throw URLError(.badURL) }
        if ForumSite.origin(request.url) == nil {
            guard image else { throw URLError(.badURL) }
            return try await fetch(request, image: true, via: current)
        }
        return try await withReadRoute(manager: manager) { route in
            var routed = route.site.resolve(request)
            if route.site == .mirror { routed.timeoutInterval = image ? 12 : 6 }
            let result = try await fetch(routed, image: image, via: route)
            if route.site == .mirror && ForumSite.unavailable(result.1, data: result.0, image: image) {
                throw URLError(.badServerResponse)
            }
            return result
        }
    }

    private func fetch(_ request: URLRequest, image: Bool, via original: ForumRoute) async throws -> (Data, URLResponse) {
        defer { withExtendedLifetime(original) {} }
        let session = image ? original.images : original.api
        guard original.tunnel != nil, await NodeManager.shared.automatic else {
            return try await session.data(for: request)
        }
        let operation = Task { try await session.data(for: request) }
        let monitor = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            await NodeManager.shared.recover(original, failed: false)
            let next = self.current
            if !Task.isCancelled && next !== original && next.tunnel != nil { operation.cancel() }
        }
        defer { monitor.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                monitor.cancel()
                operation.cancel()
            }
        } catch {
            monitor.cancel()
            try Task.checkCancellation()
            if current === original {
                guard let failure = error as? URLError, failure.code != .cancelled else { throw error }
                await NodeManager.shared.recover(original, failed: true)
            }
            try Task.checkCancellation()
            let next = current
            guard next !== original, next.tunnel != nil else { throw error }
            defer { withExtendedLifetime(next) {} }
            return try await (image ? next.images : next.api).data(for: request)
        }
    }
}
