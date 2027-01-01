import Foundation

enum ForumSite: String, Sendable {
    case mirror = "bbs2.viva-la-vita.org"
    case main = "bbs.viva-la-vita.org"

    var home: URL { URL(string: "https://\(rawValue)/")! }
    var api: URL { URL(string: "https://\(rawValue)/api/")! }

    static func origin(_ url: URL?) -> ForumSite? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return ForumSite(rawValue: host.lowercased())
    }

    static func sameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let site = origin(a) else { return false }
        return site == origin(b)
    }

    // Never rewrite unrelated hosts, even when the query contains a forum URL.
    func resolve(_ url: URL) -> URL {
        guard let site = Self.origin(url), site != self,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.host = rawValue
        return parts.url ?? url
    }

    func resolve(_ request: URLRequest) -> URLRequest {
        var next = request
        if let url = request.url { next.url = resolve(url) }
        return next
    }

    static func unavailable(_ response: URLResponse, data: Data, image: Bool = false) -> Bool {
        guard let http = response as? HTTPURLResponse else { return true }
        let code = http.statusCode
        if (500...599).contains(code) || (300...399).contains(code) || code == 408 { return true }
        let html = response.mimeType == "text/html" || data.prefix(256).first(where: { $0 > 32 }) == 60
        if code == 403 || code == 404 { return html }
        guard (200...299).contains(code) else { return false }
        if image { return html }
        // Only GETs use this check. A login/maintenance page can return HTTP 200.
        return html || data.prefix(256).first(where: { $0 > 32 }) != 123
    }

    static func connectionFailed(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        switch code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .networkConnectionLost, .badServerResponse, .cannotParseResponse,
             .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .httpTooManyRedirects:
            return true
        default: return false
        }
    }
}

extension ForumRoute {
    var site: ForumSite { tunnel == nil ? .mirror : .main }

    func mirrorAvailable() async -> Bool {
        guard !blocked && tunnel == nil else { return false }
        var request = URLRequest(url: URL(string: "discussions?page%5Blimit%5D=1", relativeTo: ForumSite.mirror.api)!.absoluteURL)
        request.timeoutInterval = 6
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        request.setValue("VivaNative/1.0 (iOS; native Flarum client)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await api.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, ForumSite.origin(response.url) == .mirror,
              let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return doc["data"] is [Any]
    }
}

extension ForumNetwork {
    // Retain the selected transport together with its matching host. Only safe
    // reads can retry after transmission. A write gets a GET probe up front.
    func withReadRoute<Value>(manager: NodeManager, operation: (ForumRoute) async throws -> Value) async throws -> Value {
        let first = current
        try Task.checkCancellation()
        do { return try await operation(first) }
        catch {
            try Task.checkCancellation()
            guard first.site == .mirror, !first.blocked, ForumSite.connectionFailed(error) else { throw error }
            let next = try await manager.fallback(after: first)
            try Task.checkCancellation()
            return try await operation(next)
        }
    }

    func submit(_ request: URLRequest, manager: NodeManager,
                send: (ForumRoute, URLRequest) async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        let route = try await manager.routeForTransfer()
        try Task.checkCancellation()
        do {
            let result = try await send(route, route.site.resolve(request))
            if route.site == .mirror, let http = result.1 as? HTTPURLResponse,
               http.statusCode >= 500 || (http.statusCode == 403 && http.mimeType == "text/html") {
                _ = try? await manager.fallback(after: route)
            }
            return result
        } catch {
            if !Task.isCancelled && route.site == .mirror && ForumSite.connectionFailed(error) {
                _ = try? await manager.fallback(after: route)
            }
            throw error
        }
    }
}
