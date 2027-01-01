import Foundation
import AVFoundation
import CryptoKit
import SwiftUI

final class VideoStream {
    let route: ForumRoute
    let url: URL
    private let secret: String
    init(request: URLRequest, route: ForumRoute, ext: String, referrer: String) throws {
        let key = UUID().uuidString
        guard !route.blocked, let target = request.url, target.scheme == "https",
              let raw = VivaOpenVideo(route.tunnel?.port ?? 0, route.tunnel?.password ?? "", key, target.absoluteString,
                                      request.value(forHTTPHeaderField: "Cookie") ?? "", ext, referrer)
        else { throw ForumError.message("无法建立视频连接，请检查网络设置。") }
        defer { free(raw) }
        guard let local = URL(string: String(cString: raw)), local.host == "127.0.0.1", local.port != nil else { throw URLError(.badURL) }
        self.route = route
        self.url = local
        self.secret = key
    }
    deinit {
        guard let port = url.port else { return }
        let password = secret
        DispatchQueue.global().async { VivaStop(Int32(port), password) }
    }
}

extension VideoSource {
    var ext: String {
        let suffix = attachmentID == nil ? url.pathExtension : (filename as NSString).pathExtension
        return Self.extensions.contains(suffix.lowercased()) ? suffix.lowercased() : "mp4"
    }
    var title: String {
        let value = filename.isEmpty ? url.lastPathComponent : filename
        return value.isEmpty || (value as NSString).pathExtension.isEmpty ? "视频.\(ext)" : String(value.prefix(120))
    }
    func key(owner: String) -> String {
        let input = owner + "|" + (attachmentID.flatMap(AttachmentSession.fileID) ?? ForumSite.main.resolve(url).absoluteString)
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func open(postID: String?, token: String?) async throws -> VideoStream {
        let (request, route) = try await request(postID: postID, token: token)
        try Task.checkCancellation()
        return try VideoStream(request: request, route: route, ext: ext, referrer: request.value(forHTTPHeaderField: "Referer") ?? referrer)
    }
}

private final class OfflineHLS: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
    var progress: @Sendable (Double) -> Void = { _ in }
    private var location: URL?
    private var completion: CheckedContinuation<URL, Error>?

    func save(_ url: URL) async throws -> URL {
        let config = URLSessionConfiguration.background(withIdentifier: "local.bixer.video." + UUID().uuidString)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = false
        let session = AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
        defer { session.finishTasksAndInvalidate() }
        let asset = AVURLAsset(url: url)
        guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: "论坛视频", assetArtworkData: nil, options: nil) else {
            throw ForumError.message("该视频没有可供离线保存的版本。")
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        self.location = location
    }
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let total = timeRangeExpectedToLoad.duration.seconds
        let seconds = totalTimeRangesLoaded.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        if total.isFinite && total > 0 && seconds.isFinite { progress(min(1, seconds / total)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { completion = nil }
        if let error { completion?.resume(throwing: error) }
        else if let location { completion?.resume(returning: location) }
        else { completion?.resume(throwing: URLError(.cannotCreateFile)) }
    }
}

struct SavedVideo: Codable, Identifiable {
    let id: String
    let owner: String
    let name: String
    let relativePath: String
    let created: Date
    let hls: Bool
    var url: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(relativePath) }
}

@MainActor
final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()
    @Published private(set) var entries: [SavedVideo] = []
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private let files = FileManager.default
    private let root: URL
    private var index: URL { root.appendingPathComponent("library.json") }

    private init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        var directory = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([SavedVideo].self, from: data) {
            entries = saved.filter { files.fileExists(atPath: $0.url.path) }
        }
    }
    private func save(_ videos: [SavedVideo]) throws {
        try JSONEncoder().encode(videos).write(to: index, options: [.atomic,.completeFileProtection])
        entries = videos
    }
    func remove(_ video: SavedVideo) {
        do {
            if files.fileExists(atPath: video.url.path) { try files.removeItem(at: video.url) }
            try save(entries.filter { $0.id != video.id })
        } catch { errors[video.id] = error.localizedDescription }
    }
    func cancel(_ id: String) { jobs[id]?.cancel() }
    func cancelAll() { for task in jobs.values { task.cancel() } }

    func start(_ source: VideoSource, postID: String?, owner: String, token: String?) {
        let id = source.key(owner: owner)
        guard jobs[id] == nil else { return }
        errors[id] = nil
        progress[id] = 0
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in
                if self.jobs[id] != nil { self.progress[id] = value }
            }
        }
        jobs[id] = Task {
            defer { jobs[id] = nil; progress[id] = nil }
            do {
                let stream = try await source.open(postID: postID, token: token)
                defer { withExtendedLifetime(stream) {} }
                let hls = source.ext == "m3u8"
                let local: URL
                if hls {
                    let offline = OfflineHLS()
                    offline.progress = report
                    local = try await offline.save(stream.url)
                } else {
                    let delegate = DownloadRedirects()
                    delegate.progress = { report($0 ?? 0) }
                    let config = URLSessionConfiguration.ephemeral
                    config.timeoutIntervalForRequest = 90
                    config.httpShouldSetCookies = false
                    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                    defer { session.invalidateAndCancel() }
                    let (file, response) = try await session.download(from: stream.url)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        throw ForumError.message("视频下载失败，请检查网络、登录状态和链接有效期。")
                    }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    try VideoFile.validate(response, prefix: try handle.read(upToCount: 256) ?? Data())
                    try Task.checkCancellation()
                    local = root.appendingPathComponent(id).appendingPathExtension(source.ext)
                    if files.fileExists(atPath: local.path) { try files.removeItem(at: local) }
                    try files.moveItem(at: file, to: local)
                }
                do {
                    try Task.checkCancellation()
                    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path + "/"
                    let path = local.resolvingSymlinksInPath().standardizedFileURL.path
                    guard path.hasPrefix(home), files.fileExists(atPath: path) else { throw URLError(.cannotCreateFile) }
                    let entry = SavedVideo(id: id, owner: owner, name: source.title, relativePath: String(path.dropFirst(home.count)), created: Date(), hls: hls)
                    try save([entry] + entries.filter { $0.id != id })
                } catch { try? files.removeItem(at: local); throw error }
            } catch {
                if !Task.isCancelled { errors[id] = error.localizedDescription }
            }
        }
    }
}
