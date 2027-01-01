import SwiftUI

private struct ForumPostIDKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var forumPostID: String? { get { self[ForumPostIDKey.self] } set { self[ForumPostIDKey.self] = newValue } }
}

private final class ForumPageOriginGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard ForumSite.sameOrigin(task.originalRequest?.url, request.url) else { completionHandler(nil); return }
        completionHandler(request)
    }
}

enum AttachmentSession {
    static func isForumOrigin(_ url: URL?) -> Bool {
        ForumSite.origin(url) != nil
    }
    static func csrfToken(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""csrfToken"\s*:\s*"([A-Za-z0-9_-]+)""#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }
    // Logged-in posts may carry a server-issued suffix. Treat it as opaque,
    // preserve it verbatim for requests and keep it out of saved file keys.
    static func fileID(_ identifier: String) -> String? {
        guard identifier.utf8.count <= 256 else { return nil }
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 4,
              let first = parts.first, first.utf8.count == 36, UUID(uuidString: String(first)) != nil,
              parts.dropFirst().allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { return nil }
        return String(first)
    }
    static func request(uuid: String, postID: String, csrf: String, cookies: [HTTPCookie], site: ForumSite = .mirror) throws -> URLRequest {
        guard fileID(uuid) != nil, !postID.isEmpty, postID.allSatisfy(\.isNumber),
              !csrf.isEmpty, csrf.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw ForumError.message("附件下载信息不完整，请重新打开帖子后重试。")
        }
        let url = site.api.appendingPathComponent("fof/download").appendingPathComponent(uuid).appendingPathComponent(postID).appendingPathComponent(csrf)
        var request = URLRequest(url: url)
        let allowed = cookies.filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == site.rawValue }
        for (key, value) in HTTPCookie.requestHeaderFields(with: allowed) { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        return request
    }
    static func isVerificationResponse(_ response: URLResponse) -> Bool {
        let mime = response.mimeType?.lowercased() ?? ""
        guard mime.contains("text/html") || mime.contains("application/json") else { return false }
        // HTML and JSON can also be legitimate user attachments.
        let disposition = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return !disposition.contains("attachment") && !disposition.contains("filename=") && !disposition.contains("filename*=")
    }
    static func prepare(uuid: String, postID: String, token: String) async throws -> (URLRequest, ForumRoute) {
        try await ForumNetwork.shared.withReadRoute(manager: NodeManager.shared) { route in
            let request = try await establish(uuid: uuid, postID: postID, token: token, route: route)
            return (request, route)
        }
    }
    private static func establish(uuid: String, postID: String, token: String, route: ForumRoute) async throws -> URLRequest {
        let home = route.site.home
        let config = route.configuration()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--attachment-video") && ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            config.protocolClasses = [FixtureProtocol.self]
        }
        #endif
        config.timeoutIntervalForRequest = route.tunnel == nil ? 6 : 30
        guard let cookie = HTTPCookie(properties: [.domain: route.site.rawValue, .path: "/", .name: "flarum_remember", .value: token, .secure: "TRUE"]) else { throw ForumError.unauthorized }
        config.httpCookieStorage?.setCookie(cookie)
        let session = URLSession(configuration: config, delegate: ForumPageOriginGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var homeRequest = URLRequest(url: home)
        homeRequest.setValue("VivaNative/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: homeRequest)
        if route.site == .mirror, let http = response as? HTTPURLResponse,
           http.statusCode >= 500 || (300...399).contains(http.statusCode) || http.statusCode == 403 {
            throw URLError(.badServerResponse)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), ForumSite.sameOrigin(home, http.url),
              let html = String(data: data, encoding: .utf8), let csrf = csrfToken(in: html) else {
            if route.site == .mirror && (response as? HTTPURLResponse)?.statusCode == 200 { throw URLError(.badServerResponse) }
            throw ForumError.message("论坛未能建立附件下载会话。请重新登录或稍后重试。")
        }
        return try request(uuid: uuid, postID: postID, csrf: csrf, cookies: session.configuration.httpCookieStorage?.cookies(for: home) ?? [], site: route.site)
    }
}
