import Foundation
import SwiftSoup

struct VideoSource: Hashable {
    let url: URL
    var attachmentID: String? = nil
    var filename: String = ""
    var fileSize: String = ""
    var referrer: String = ForumSite.mirror.home.absoluteString
    static func sharedClip(_ text: String) -> VideoSource? {
        guard text.utf8.count < 32768,
              let values = try? JSONDecoder().decode([String:String].self, from: Data(text.utf8)),
              let link = values["vivaVideo"], link.lowercased().hasPrefix("https://"),
              let url = mediaURL(link),
              let origin = values["origin"], let page = URL(string: origin),
              page.scheme == "https", page.user == nil, let host = page.host else { return nil }
        return VideoSource(url: url, referrer: "https://\(host)/")
    }
    static let extensions = ["mp4","m4v","mov","m3u8","webm","ogv","mkv","avi","mpeg","mpg","3gp"]
    static func isVideo(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
    static func mediaURL(_ value: String) -> URL? {
        guard let original = NativeHTML.safeURL(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              original.user == nil, original.host != nil else { return nil }
        if original.scheme == "http" {
            var secure = URLComponents(url: original, resolvingAgainstBaseURL: false)
            secure?.scheme = "https"
            if secure?.port == 80 { secure?.port = nil }
            return secure?.url
        }
        return original.scheme == "https" ? original : nil
    }
    static func find(_ element: Element) -> URL? {
        let tag = element.tagName().lowercased()
        let elements = [element] + ((try? element.select("source").array()) ?? [])
        var candidates: [URL] = []
        for e in elements {
            for attr in (tag == "a" ? ["href"] : ["data-video-src","data-src","data-original","data-lazy-src","src"]) {
                guard let url = mediaURL((try? e.attr(attr)) ?? "") else { continue }
                if ["a","iframe","img"].contains(tag) && !isVideo(url) { continue }
                candidates.append(url)
                break
            }
        }
        return candidates.first(where: { ["mp4","mov","m4v","m3u8"].contains($0.pathExtension.lowercased()) }) ?? candidates.first
    }
    // FoF puts the icon, name, size and permission notice in adjacent controls.
    // Never use the joined control label as the filename.
    static func attachmentMetadata(_ element: Element) -> (name: String, size: String)? {
        let nodes = ((try? element.select("div,span,a,button,video,source").array()) ?? []).filter { $0 !== element } + [element]
        let text = (try? element.text()) ?? ""
        let sizePattern = #"(?i)\d+(?:[.,]\d+)?\s*(?:[KMGT]i?B|bytes?)"#
        let namePattern = #"(?i)\.(mp4|m4v|mov|webm|avi|mkv|ogv|mpeg|mpg|3gp)(?=$|\s|[(（]|\d+(?:[.,]\d+)?\s*[KMGT]i?B|需要登录|下载)"#
        func size(after name: String) -> String {
            let tail = text.range(of: name).map { String(text[$0.upperBound...]) } ?? text
            guard let match = tail.range(of: sizePattern, options: .regularExpression) else { return "" }
            return String(tail[match])
        }
        var hasVideo = false
        for node in nodes {
            if node.tagName() == "video" { hasVideo = true }
            for key in ["data-mime","data-mime-type","type"] {
                if ((try? node.attr(key)) ?? "").lowercased().hasPrefix("video/") { hasVideo = true }
            }
            let labels = ["data-filename","data-file-name","data-name","title","download","aria-label"].compactMap { try? node.attr($0) } + [(try? node.text()) ?? ""]
            for value in labels {
                let label = (value.removingPercentEncoding ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
                if let match = label.range(of: namePattern, options: .regularExpression) {
                    let name = String(label[..<match.upperBound])
                    return (name, size(after: name))
                }
            }
        }
        return hasVideo ? ("video.mp4", size(after: "video.mp4")) : nil
    }

    func request(postID: String?, token: String?) async throws -> (URLRequest, ForumRoute) {
        let route: ForumRoute
        var request: URLRequest
        if let attachmentID {
            guard let token, !token.isEmpty, let postID else { throw ForumError.unauthorized }
            (request, route) = try await AttachmentSession.prepare(uuid: attachmentID, postID: postID, token: token)
        } else {
            guard url.scheme == "https", url.user == nil else { throw URLError(.badURL) }
            route = try await NodeManager.shared.routeForTransfer()
            request = URLRequest(url: route.site.resolve(url))
        }
        let origin = URL(string: referrer).map { route.site.resolve($0) } ?? route.site.home
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("VivaNative/1.2.7 (iOS)", forHTTPHeaderField: "User-Agent")
        return (request, route)
    }
}

enum VideoFile {
    static func validate(_ response: URLResponse, prefix: Data) throws {
        let mime = response.mimeType?.lowercased() ?? ""
        let text = String(decoding: prefix.prefix(128), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mime.contains("mpegurl") || text.hasPrefix("#extm3u") {
            throw ForumError.message("该地址提供的是分段播放列表，请使用离线下载。")
        }
        guard !prefix.isEmpty, !mime.hasPrefix("text/"), !mime.contains("json"), !mime.hasPrefix("image/"),
              !text.hasPrefix("<"), !text.hasPrefix("{") else {
            throw ForumError.message("服务器没有返回视频，可能需要登录或原链接已过期。")
        }
    }
}
