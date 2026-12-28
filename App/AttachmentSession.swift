import SwiftUI

private struct ForumPostIDKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var forumPostID: String? { get { self[ForumPostIDKey.self] } set { self[ForumPostIDKey.self] = newValue } }
}

private final class ForumPageOriginGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard AttachmentSession.isForumOrigin(request.url) else { completionHandler(nil); return }
        completionHandler(request)
    }
}

enum AttachmentSession {
    static func isForumOrigin(_ url: URL?) -> Bool {
        url?.scheme == "https" && url?.host == "bbs.viva-la-vita.org" && (url?.port == nil || url?.port == 443)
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
    static func request(uuid: String, postID: String, csrf: String, cookies: [HTTPCookie]) throws -> URLRequest {
        guard fileID(uuid) != nil, !postID.isEmpty, postID.allSatisfy(\.isNumber),
              !csrf.isEmpty, csrf.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw ForumError.message("附件下载信息不完整，请重新打开帖子后重试。")
        }
        let url = ForumAPI.baseURL.appendingPathComponent("fof/download").appendingPathComponent(uuid).appendingPathComponent(postID).appendingPathComponent(csrf)
        var request = URLRequest(url: url)
        let allowed = cookies.filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "bbs.viva-la-vita.org" }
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
    static func prepare(uuid: String, postID: String, token: String) async throws -> URLRequest {
        let home = URL(string: "https://bbs.viva-la-vita.org/")!
        let route = ForumNetwork.shared.current
        defer { withExtendedLifetime(route) {} }
        let config = route.configuration()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--attachment-video") && ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            config.protocolClasses = [FixtureProtocol.self]
        }
        #endif
        config.timeoutIntervalForRequest = 30
        guard let cookie = HTTPCookie(properties: [.domain: "bbs.viva-la-vita.org", .path: "/", .name: "flarum_remember", .value: token, .secure: "TRUE"]) else { throw ForumError.unauthorized }
        config.httpCookieStorage?.setCookie(cookie)
        let session = URLSession(configuration: config, delegate: ForumPageOriginGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var homeRequest = URLRequest(url: home)
        homeRequest.setValue("VivaNative/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: homeRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), isForumOrigin(http.url),
              let html = String(data: data, encoding: .utf8), let csrf = csrfToken(in: html) else {
            throw ForumError.message("论坛未能建立附件下载会话。请重新登录或稍后重试。")
        }
        return try request(uuid: uuid, postID: postID, csrf: csrf, cookies: session.configuration.httpCookieStorage?.cookies(for: home) ?? [])
    }
}
