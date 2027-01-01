import SwiftUI
import QuickLook

final class DownloadLifetime: ObservableObject {
    private var directory: URL?
    func own(_ newDirectory: URL) {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = newDirectory
    }
    deinit { if let directory { try? FileManager.default.removeItem(at: directory) } }
}

final class DownloadRedirects: NSObject, URLSessionDownloadDelegate {
    var progress: @Sendable (Double?) -> Void = { _ in }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) { }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme == "https" else { completionHandler(nil); return }
        var next = request
        if !ForumSite.sameOrigin(task.originalRequest?.url, request.url) {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(next)
    }
}

struct AttachmentDownloadView: View {
    let uuid: String?
    let mediaURL: URL?
    let title: String
    init(uuid: String, title: String) { self.uuid = uuid; self.title = title; mediaURL = nil }
    init(mediaURL: URL, title: String) { self.mediaURL = mediaURL; self.title = title; uuid = nil }
    @EnvironmentObject private var store: AppStore
    @Environment(\.forumPostID) private var postID
    @State private var busy = false
    @State private var error: String?
    @State private var preview: URL?
    @State private var localFile: URL?
    @State private var task: Task<Void, Never>?
    @State private var progress: Double?
    @State private var exporting = false
    @StateObject private var lifetime = DownloadLifetime()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if let localFile { preview = localFile }
                else if uuid != nil && store.session == nil { store.showLogin = true }
                else { task = Task { await download() } }
            } label: {
                HStack { if busy { ProgressView() } else { Image(systemName: "arrow.down.doc") }; Text(title.isEmpty ? "下载附件" : title).multilineTextAlignment(.leading); Spacer() }.frame(minHeight: 44)
            }.disabled(busy)
            if busy { ProgressView(value: progress); Button("取消下载") { task?.cancel() } }
            if localFile != nil { Button("保存到文件") { exporting = true }.frame(minHeight: 44) }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.errorText) }
        }
        .quickLookPreview($preview)
        .sheet(isPresented: $exporting) { if let localFile { FileExportPicker(url: localFile, lifetime: lifetime) } }
        .onDisappear { task?.cancel() }
        .onChange(of: store.owner) { _, _ in task?.cancel(); localFile = nil; preview = nil; progress = nil }
    }
    private func download() async {
        guard !busy else { return }
        if let uuid, AttachmentSession.fileID(uuid) == nil { return }
        busy = true; error = nil; defer { busy = false }
        do {
            let route: ForumRoute
            var request: URLRequest
            if let uuid {
                guard let postID, let token = store.token else { throw ForumError.message("请登录并从具体帖子中下载附件。") }
                (request, route) = try await AttachmentSession.prepare(uuid: uuid, postID: postID, token: token)
            }
            else if let mediaURL, mediaURL.scheme == "https" {
                if mediaURL.pathExtension.lowercased() == "m3u8" { throw ForumError.message("此视频是分段流媒体，不能直接另存为单个视频文件。可以在线播放。") }
                route = try await NodeManager.shared.routeForTransfer()
                request = URLRequest(url: route.site.resolve(mediaURL))
            } else { throw ForumError.message("该文件不提供可直接下载的 HTTPS 地址。") }
            try Task.checkCancellation()
            defer { withExtendedLifetime(route) {} }
            let config = route.configuration()
            config.httpShouldSetCookies = false
            let delegate = DownloadRedirects()
            delegate.progress = { value in Task { @MainActor in progress = value } }
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            request.timeoutInterval = 1200
            let (temporary, response) = try await session.download(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let handle = try FileHandle(forReadingFrom: temporary); defer { try? handle.close() }
                try store.api.validate(try handle.read(upToCount: 65536) ?? Data(), response)
            }
            try Task.checkCancellation()
            let mime = response.mimeType?.lowercased() ?? ""
            if uuid != nil && AttachmentSession.isVerificationResponse(response) { throw ForumError.message("论坛返回了验证页面，未下载到附件。请重新登录后重试。") }
            if mime.contains("mpegurl") { throw ForumError.message("此地址返回的是分段播放列表，不能作为完整视频文件保存。") }
            let name = URL(fileURLWithPath: response.suggestedFilename ?? "attachment").lastPathComponent
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VivaPreview-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            lifetime.own(directory)
            let target = directory.appendingPathComponent(name)
            try FileManager.default.moveItem(at: temporary, to: target)
            if let previous = localFile { try? FileManager.default.removeItem(at: previous) }
            localFile = target; progress = 1
        } catch is CancellationError { }
        catch { if (error as? URLError)?.code != .cancelled { self.error = error.localizedDescription } }
    }
}

struct FileExportPicker: UIViewControllerRepresentable {
    let url: URL
    let lifetime: DownloadLifetime
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) { }
}
