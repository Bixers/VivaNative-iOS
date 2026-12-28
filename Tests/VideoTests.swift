import XCTest
import AVFoundation
@testable import VivaNative

final class VideoTests: XCTestCase {
    func testVideoStreamAndDownloadedBytes() async throws {
        let source = VideoSource(url: URL(string: "https://fixture.invalid/test-pattern.mp4")!)
        let stream = try await source.open(postID: nil, token: nil)
        defer { withExtendedLifetime(stream) {} }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: stream.url)
        request.setValue("bytes=4-7", forHTTPHeaderField: "Range")
        let (sample, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(String(decoding: sample, as: UTF8.self), "ftyp")
        let asset = AVURLAsset(url: stream.url)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: CMTime(seconds: 4, preferredTimescale: 600))
        XCTAssertEqual(frame.image.width, 320)
        let (file, _) = try await session.download(from: stream.url)
        XCTAssertEqual(try Data(contentsOf: file).count, 28113)
    }
    func testSafariImportUsesHTTPSOriginWithoutTokens() throws {
        let raw = #"{"vivaVideo":"https://media.example/film.mp4","origin":"https://page.example/v?t=private"}"#
        let video = try XCTUnwrap(VideoSource.sharedClip(raw))
        XCTAssertEqual(video.referrer, "https://page.example/")
        XCTAssertNil(VideoSource.sharedClip(raw.replacingOccurrences(of: "https://media", with: "file://media")))
    }
    func testVideoLinksLazyTagsAndPosterWrappers() {
        let html = """
        <p><a href='/assets/movie.MP4?sig=a&amp;v=b'><img src='/cover.jpg'></a></p>
        <video data-src='/assets/live.m3u8'></video>
        <video><source src='/a.webm'><source data-src='/a.mov' type='video/quicktime'></video>
        <img src='/b.mp4'>
        <iframe src='https://player.example.org/watch/abc'></iframe>
        """
        let blocks = NativeHTML.parse(html)
        XCTAssertEqual(blocks.filter { $0.kind == .video }.compactMap { $0.url?.lastPathComponent }, ["movie.MP4","live.m3u8","a.mov","b.mp4"])
        XCTAssertEqual(blocks.first?.url?.query, "sig=a&v=b")
        XCTAssertEqual(blocks.last?.kind, .link)
        XCTAssertFalse(blocks.contains { $0.kind == .image })
    }
    func testAttachmentRecognitionPreservesPermissionCheck() {
        let id = "123e4567-e89b-12d3-a456-426614174000"
        let blocks = NativeHTML.parse("<div data-fof-upload-download-uuid='\(id)'><div>演示.mp4</div><div>5 MB</div></div>")
        XCTAssertEqual(blocks.first?.kind, .video)
        XCTAssertEqual(blocks.first?.attachmentID, id)
        XCTAssertEqual(NativeHTML.parse("<div data-fof-upload-download-uuid='\(id)'>notes.txt</div>").first?.kind, .attachment)
        XCTAssertFalse(NativeHTML.parse("<a href='javascript:bad.mp4'>bad</a>").contains { $0.kind == .video })
    }
    func testForumVideoAttachmentSeparatesButtonTextFromSizeAndPermission() throws {
        let uuid = "123e4567-e89b-12d3-a456-426614174000"
        for body in [
            "<div class='Button'><i></i></div><div class='Button'>clip.mp4</div><div class='Button'>29MB</div><div>需要登录</div>",
            "<span>clip.mp4</span><span>29MB</span>",
            "clip.mp429MB需要登录",
            "<span data-filename='clip.mp4'>下载</span>29MB"
        ] {
            let html = "<div class='ButtonGroup' data-fof-upload-download-uuid='\(uuid)'>\(body)</div>"
            let block = try XCTUnwrap(NativeHTML.parse(html).first)
            XCTAssertEqual(block.kind, .video)
            XCTAssertEqual(block.caption, "clip.mp4")
            XCTAssertEqual(block.attachmentID, uuid)
            XCTAssertEqual(block.attachmentSize, "29MB")
        }
        let archive = "<div data-fof-upload-download-uuid='\(uuid)'><div>clip.mp4.zip</div><div>29MB</div></div>"
        XCTAssertEqual(NativeHTML.parse(archive).first?.kind, .attachment)
    }
    func testSignedAttachmentKeepsRequestButNotLibraryKey() throws {
        let id = "123e4567-e89b-12d3-a456-426614174000"
        let signed = id + ".10001.1800000000.abcdefghijklmnopqrstuv0123456789"
        let html = """
        <div class="ButtonGroup" data-fof-upload-download-uuid="\(signed)"><div class="Button hasIcon Button--icon Button--primary"><i class="fas fa-download"></i></div><div class="Button"><span class="fof-upload-download-label">sample-attachment.mp4</span></div><div class="Button">29MB</div></div>
        """
        let block = try XCTUnwrap(NativeHTML.parse(html).first)
        XCTAssertEqual(block.kind, .video)
        XCTAssertEqual(block.caption, "sample-attachment.mp4")
        XCTAssertEqual(block.attachmentSize, "29MB")
        XCTAssertEqual(block.attachmentID, signed)
        let url = try XCTUnwrap(block.url)
        let request = try AttachmentSession.request(uuid: signed, postID: "42", csrf: "sample", cookies: [])
        XCTAssertEqual(request.url?.path, "/api/fof/download/\(signed)/42/sample")
        let clip = VideoSource(url: url, attachmentID: signed)
        XCTAssertEqual(clip.key(owner: "1"), VideoSource(url: url, attachmentID: id).key(owner: "1"))
        XCTAssertNotEqual(clip.key(owner: "1"), clip.key(owner: "2"))
        let other = NativeHTML.parse(html.replacingOccurrences(of: ".mp4", with: ".pdf"))
        XCTAssertEqual(other.first?.kind, .attachment)
        XCTAssertEqual(other.first?.url?.lastPathComponent, signed)
        for bad in [id + ".x../abc", id + ".a.b.c?other", id + ".1.2.%2F", id + ".a.b.", "wrong.a.b.c"] {
            XCTAssertThrowsError(try AttachmentSession.request(uuid: bad, postID: "42", csrf: "sample", cookies: []))
        }
    }

    func testForumVideoRequiresLoginAndPost() async {
        let source = VideoSource(url: ForumAPI.baseURL, attachmentID: UUID().uuidString, filename: "clip.mp4")
        let cases: [(String?, String?)] = [(nil, "fixture"), ("1", nil)]
        for (post, token) in cases {
            do {
                _ = try await source.request(postID: post, token: token)
                XCTFail("Protected video opened without a post or session")
            } catch ForumError.unauthorized {} catch { XCTFail("unexpected failure") }
        }
    }
    func testMediaCannotBeAnHTMLLoginPage() throws {
        let url = URL(string: "https://cdn.example.org/a.mp4")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        XCTAssertThrowsError(try VideoFile.validate(response, prefix: Data("<html>".utf8)))
        let disguised = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/octet-stream"])!
        XCTAssertThrowsError(try VideoFile.validate(disguised, prefix: Data("<!doctype html>".utf8)))
        XCTAssertNoThrow(try VideoFile.validate(disguised, prefix: Data([0,0,0,20,102,116,121,112])))
    }
}
