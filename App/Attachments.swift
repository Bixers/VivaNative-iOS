import Foundation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import ImageIO

struct PickedMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data) { received in
            let source = received.file
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VivaImports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
            try MultipartFile.copy(source: source, destination: url)
            return PickedMedia(url: url)
        }
    }
}

struct UploadFile: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let mime: String
    let bytes: Int64
    var progress = 0.0
    var state = "等待上传"
    var error: String?
    var bbcode: String?
    var thumbnail: Data?
}

enum MultipartFile {
    static func copy(source: URL, destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        do {
            while let data = try input.read(upToCount: 1_048_576), !data.isEmpty { try Task.checkCancellation(); try output.write(contentsOf: data) }
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
    }
    static func create(source: URL, filename: String, mime: String, boundary: String) throws -> URL {
        let safeName = filename.replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_").replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\\", with: "_")
        let safeMime = mime.contains("\r") || mime.contains("\n") ? "application/octet-stream" : mime
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("viva-multipart-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close(); try? output.close() }
        do {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files[]\"; filename=\"\(safeName)\"\r\nContent-Type: \(safeMime)\r\n\r\n".utf8))
            while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                try Task.checkCancellation(); try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return destination
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    let progress: @Sendable (Double) -> Void
    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { progress(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let u = request.url, ForumSite.sameOrigin(task.originalRequest?.url, u), u.path.hasPrefix("/api/") else { completionHandler(nil); return }
        completionHandler(request)
    }
}

extension ForumAPI {
    func upload(_ file: UploadFile, token: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Resource {
        let boundary = "VivaNative-\(UUID().uuidString)"
        let preparation = Task.detached(priority: .utility) {
            try MultipartFile.create(source: file.url, filename: file.name, mime: file.mime, boundary: boundary)
        }
        let multipart = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        defer { try? FileManager.default.removeItem(at: multipart) }
        try Task.checkCancellation()
        var request = try request(path: "fof/upload", method: "POST", token: token)
        request.timeoutInterval = 1200
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response): (Data, URLResponse)
        if let injectedSession {
            (data, response) = try await injectedSession.upload(for: request, fromFile: multipart, delegate: UploadProgress(progress))
        } else {
            (data, response) = try await ForumNetwork.shared.submit(request, manager: NodeManager.shared) { route, routed in
                try await route.api.upload(for: routed, fromFile: multipart, delegate: UploadProgress(progress))
            }
        }
        try validate(data, response)
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard let resource = document.data.first, resource.type == "files", !resource.text("bbcode").isEmpty else {
            throw ForumError.message("附件可能已上传，但服务器没有返回可插入的内容。请先在网页版的附件库确认，再决定是否重试。")
        }
        return resource
    }
}

@MainActor final class AttachmentQueue: ObservableObject {
    @Published var files: [UploadFile] = [] { didSet { ownedFileURLs = files.map(\.url) } }
    @Published var running = false
    @Published var importing = false
    @Published var selectionError: String?
    private var task: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var ownedFileURLs: [URL] = []
    deinit {
        task?.cancel()
        importTask?.cancel()
        for url in ownedFileURLs { try? FileManager.default.removeItem(at: url) }
    }
    func add(_ url: URL, copied: Bool = false) throws {
        let file = try Self.prepare(url, copied: copied)
        files.append(file); ownedFileURLs.append(file.url)
    }
    nonisolated static func prepare(_ url: URL, copied: Bool = false) throws -> UploadFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let owned: URL
        if copied { owned = url }
        else {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VivaImports", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            owned = dir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try MultipartFile.copy(source: url, destination: owned)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: owned.path)
        let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let name = copied ? String(url.lastPathComponent.dropFirst(37)) : url.lastPathComponent
        var file = UploadFile(url: owned, name: name.isEmpty ? "attachment" : name, mime: mime, bytes: bytes)
        if mime.hasPrefix("image/"), let source = CGImageSourceCreateWithURL(owned as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
            file.thumbnail = UIImage(cgImage: image).jpegData(compressionQuality: 0.75)
        }
        return file
    }
    func importFiles(_ urls: [URL], start: @escaping () -> Void) {
        guard !importing else { return }
        importing = true; selectionError = nil
        importTask = Task {
            defer { importing = false }
            for url in urls {
                if Task.isCancelled { break }
                do {
                    let copy = Task.detached(priority: .utility) { try Self.prepare(url) }
                    let file = try await withTaskCancellationHandler { try await copy.value } onCancel: { copy.cancel() }
                    files.append(file); ownedFileURLs.append(file.url)
                } catch is CancellationError { break }
                catch { selectionError = error.localizedDescription }
            }
            if !Task.isCancelled { start() }
        }
    }
    func importPhotos(_ items: [PhotosPickerItem], start: @escaping () -> Void) {
        guard !items.isEmpty, !importing else { return }
        importing = true; selectionError = nil
        importTask = Task {
            defer { importing = false }
            for item in items {
                if Task.isCancelled { break }
                do {
                    if let media = try await item.loadTransferable(type: PickedMedia.self) { try add(media.url, copied: true) }
                    else { selectionError = "未能读取选中的照片或视频，请从“文件”中选择，或确认 iCloud 文件已经下载。" }
                } catch is CancellationError { break }
                catch { selectionError = "读取文件失败：\(error.localizedDescription)" }
            }
            if !Task.isCancelled { start() }
        }
    }
    func start(api: ForumAPI, token: String, insert: @escaping (String) -> Void) {
        guard !running else { return }
        running = true
        task = Task {
            defer { running = false }
            for snapshot in files where snapshot.bbcode == nil && snapshot.error == nil {
                if Task.isCancelled { break }
                update(snapshot.id) { $0.state = "正在上传" }
                do {
                    let uploaded = try await api.upload(snapshot, token: token) { [weak self] progress in
                        Task { @MainActor in self?.update(snapshot.id) { $0.progress = progress; $0.state = progress >= 1 ? "服务器处理中" : "正在上传" } }
                    }
                    let code = uploaded.text("bbcode")
                    update(snapshot.id) { $0.bbcode = code; $0.progress = 1; $0.state = "已插入正文" }
                    insert(code)
                    try? FileManager.default.removeItem(at: snapshot.url)
                } catch {
                    update(snapshot.id) { $0.state = "上传未完成"; $0.error = error.localizedDescription }
                }
            }
        }
    }
    func retry(_ id: UUID) { update(id) { $0.error = nil; $0.progress = 0; $0.state = "等待上传" } }
    func remove(_ id: UUID) {
        guard !running, let file = files.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: file.url); files.removeAll { $0.id == id }
    }
    func cancel() { task?.cancel(); importTask?.cancel() }
    func update(_ id: UUID, change: (inout UploadFile) -> Void) {
        if let index = files.firstIndex(where: { $0.id == id }) { change(&files[index]) }
    }
}

struct AttachmentPickerView: View {
    @ObservedObject var queue: AttachmentQueue
    let canUpload: Bool
    var submitting = false
    let start: () -> Void
    @State private var photos: [PhotosPickerItem] = []
    @State private var chooseFiles = false
    @State private var retryID: UUID?
    var body: some View {
        Section {
            PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                Label("照片或视频", systemImage: "photo.on.rectangle")
            }.disabled(!canUpload || submitting || queue.importing || queue.running)
            Button { chooseFiles = true } label: { Label("从文件选择附件", systemImage: "paperclip") }.disabled(!canUpload || submitting || queue.importing || queue.running)
            if queue.importing { ProgressView("正在读取照片或视频…"); Button("停止读取", role: .destructive) { queue.cancel() } }
            if let error = queue.selectionError { Text(error).foregroundStyle(Theme.errorText).font(.footnote) }
            ForEach(queue.files) { file in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Group {
                            if let data = file.thumbnail, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFill() }
                            else { Image(systemName: file.mime.hasPrefix("video/") ? "video" : "doc").font(.title2).foregroundStyle(Theme.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.tint.opacity(0.1)) }
                        }.frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 10))
                        Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Spacer(minLength: 0)
                        if file.bbcode != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.tint).accessibilityLabel("上传完成") }
                    }
                    Text("\(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)) · \(file.state)").font(.caption).foregroundStyle(Theme.secondaryText)
                    if file.state == "正在上传" || file.state == "服务器处理中" { ProgressView(value: file.progress) }
                    if let error = file.error {
                        Text(error).font(.footnote).foregroundStyle(Theme.errorText)
                        Button("检查后重试") { retryID = file.id }.disabled(queue.running || submitting)
                    }
                    if !queue.running && file.bbcode == nil { Button("移除此附件", role: .destructive) { queue.remove(file.id) } }
                }.padding(.vertical, 6)
            }
            if queue.running { Button("停止上传", role: .destructive) { queue.cancel() } }
            if !queue.running && !queue.importing && queue.files.contains(where: { $0.bbcode == nil && $0.error == nil }) { Button("上传待发送附件", action: start).disabled(submitting || !canUpload) }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                Button("添加测试附件") {
                    do {
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-photo.jpg")
                        try Data([0xff, 0xd8, 0xff, 0xd9]).write(to: url)
                        try queue.add(url); start()
                    } catch { queue.selectionError = error.localizedDescription }
                }.accessibilityIdentifier("fixtureUpload")
            }
            #endif
        } header: { Text("附件") } footer: {
            Text(canUpload ? "照片、视频和其他文件会上传到论坛。上传完成后即可发布；格式和大小限制由论坛决定。" : "当前账号没有附件上传权限，请确认邮箱验证或论坛账号权限。")
        }
        .fileImporter(isPresented: $chooseFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            do { queue.importFiles(try result.get(), start: start) }
            catch { queue.selectionError = error.localizedDescription }
        }
        .onChange(of: photos) { _, items in queue.importPhotos(items, start: start); photos = [] }
        .confirmationDialog("网络中断时附件可能已经上传。确认附件库中没有该文件后再重试。", isPresented: Binding(get: { retryID != nil }, set: { if !$0 { retryID = nil } }), titleVisibility: .visible) {
            Button("已确认，重新上传") { if let id = retryID { queue.retry(id); retryID = nil; start() } }
            Button("取消", role: .cancel) { retryID = nil }
        }
    }
}
