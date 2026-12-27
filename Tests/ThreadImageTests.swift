import XCTest
import UIKit
import ImageIO
@testable import WristThreads

final class ThreadImageTests: XCTestCase {
    private func detail(_ json: String) throws -> LoadedThreadDetail {
        T3Client.extractDetail(from: try JSONDecoder().decode(ThreadProjection.self, from: Data(json.utf8)))
    }

    func testImageOnlyMessagesAndDeduplicatedContext() throws {
        let result = try detail("""
        {"messages":[
          {"id":"empty","role":"user","text":" ","attachments":[null,{},{"type":"document","id":"no"}]},
          {"id":"photo","role":"user","attachments":[
            {"type":"image","id":"a","name":"Photo.png","mimeType":"image/png"},42,{"type":"image","id":""}
          ],"context":{"records":[{"kind":"image","attachmentId":"a"},{"kind":"image","attachmentId":"b"}]}},
          {"id":"result","role":"assistant","text":"Done.","attachments":{}},
          {"id":"queued","role":"user","text":"Next","attachments":[{"type":"image","id":"c"}]}
        ],"runs":[{"id":"r","status":"queued","userMessageId":"queued"}]}
        """)
        XCTAssertEqual(result.latestMessages.map(\.id), ["photo", "result"])
        XCTAssertEqual(result.latestMessages[0].images.map(\.source), [.attachment("a"), .attachment("b")])
        XCTAssertEqual(result.latestMessages[0].images.first?.label, "Photo.png")
        XCTAssertEqual(result.queuedReplies.map(\.text), ["Next"])
    }

    func testMarkdownPositionsAndGallery() throws {
        let upload = ThreadImage(source: .attachment("id"), label: "Upload")
        let content = MessageContent("""
        Before **bold** ![Plot](</work/my plot.png>) after ![](images/image%202.JPG)

        - ![Local](file:///work/image.jpeg)
        """, attachments: [upload], isExpanded: true)
        XCTAssertEqual(content.images.map(\.source), [
            upload.source, .file("/work/my plot.png"), .file("images/image 2.JPG"), .file("/work/image.jpeg")
        ])
        XCTAssertEqual(content.images.map(\.label), ["Upload", "Plot", "image 2.JPG", "Local"])
        let order = content.parts.map { part in
            switch part {
            case .image(let index): return String(index)
            case .text(_, let text): return text.map { String($0.characters) } ?? "missing"
            }
        }
        XCTAssertEqual(order, ["0", "Before bold", "1", "after", "2", "3"])
    }

    func testLinksCodeAndUnsupportedImagesNeverTriggerLoads() {
        let content = MessageContent("""
        [Plain link](/work/chart.png) and `![Code](/work/ignore.jpeg)`

        ![Remote](https://unpaired.example/image.jpg)
        ![Traversal](%2E%2E/private.jpg)
        ![Missing](file://unpaired.example/image.png)

        ```
        ![Code](/work/ignore.png)
        ```
        """, attachments: [], isExpanded: true)
        XCTAssertTrue(content.images.isEmpty)
        XCTAssertEqual(String(MessageContent.inlineAttributed("[Plain link](/work/chart.png)").characters), "Plain link")
        XCTAssertTrue(content.parts.contains {
            if case .text(_, let text?) = $0 { return String(text.characters).contains("Remote") }
            return false
        })
    }

    func testToolGalleryUsesOnlyAvailableResources() throws {
        let result = try detail("""
        {"turnItems":[
          {"id":"t","type":"dynamic_tool","output":{"content":[{"type":"text"},
            {"type":"image","mimeType":"image/png"},{"type":"image","mimeType":"image/svg+xml"},
            {"type":"image","source":{"type":"url","media_type":"image/jpeg"}},
            {"type":"image","source":{"type":"base64","media_type":"image/jpeg"}}]}},
          {"id":"hidden","type":"dynamic_tool","outputOmitted":true,"output":[{"type":"image","mimeType":"image/png"}]},
          {"id":"no","type":"dynamic_tool","viewedImagePath":"https://host/test.png"},
          {"id":"view","type":"dynamic_tool","viewedImagePath":"/work/test.png","outputOmitted":true}
        ],"visibleTurnItems":[{"item":{"id":"view","type":"dynamic_tool","viewedImagePath":"/work/test.png"}}]}
        """)
        XCTAssertEqual(result.toolImages.map(\.source), [
            .file("/work/test.png"), .tool(itemId: "t", index: 0), .tool(itemId: "t", index: 1)
        ])
    }

    func testResourceRequestsAndSignedPath() throws {
        func payload(_ source: ThreadImage.Source) throws -> NSDictionary {
            let request = ThreadImageRequest(environmentId: "env", threadId: "thread", source: source)
            let copy = try JSONDecoder().decode(ThreadImageRequest.self, from: JSONEncoder().encode(request))
            XCTAssertEqual(copy, request)
            let payload = try copy.assetPayload()
            return try XCTUnwrap(payload["resource"] as? NSDictionary)
        }
        XCTAssertEqual(try payload(.attachment("a")), ["_tag": "attachment", "attachmentId": "a"])
        XCTAssertEqual(try payload(.file("folder/a.png")), ["_tag": "media-file", "threadId": "thread", "path": "folder/a.png"])
        XCTAssertEqual(try payload(.tool(itemId: "t", index: 1)), [
            "_tag": "tool-output-image", "threadId": "thread", "itemId": "t", "index": 1
        ])
        for path in ["https://server/pic.jpg", "//server/file.png", "../secret.png", "not-an-image.txt"] {
            XCTAssertThrowsError(try payload(.file(path)))
        }
        let base = "https://paired.example:8111"
        let valid = "/api/assets/abc.d-ef_2/plot%201.png"
        XCTAssertEqual(try PhoneImagePreview.assetURL(base: base, relative: valid).absoluteString, base + valid)
        for invalid in ["//evil.com" + valid, "https://evil.com" + valid, "/api/assets/../x", "/api/assets/key/%2Ffoo",
                        "/api/assets/key/%2e%2e", "/api/assets/key/a/b.png", "/other", valid + "?next=external"] {
            XCTAssertThrowsError(try PhoneImagePreview.assetURL(base: base, relative: invalid), invalid)
        }
    }

    func testThumbnailSizesOrientationAndBudget() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let original = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 900), format: format).image { _ in
            UIColor.systemRed.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 1800, height: 900))
        }
        let rotated = UIImage(cgImage: try XCTUnwrap(original.cgImage), scale: 1, orientation: .right)
        for (data, expectedWidth) in [(original.pngData(), 896), (rotated.jpegData(compressionQuality: 1), 448)] {
            let input = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(data) as CFData, nil))
            let result = try PhoneImagePreview.encode(input)
            XCTAssertLessThanOrEqual(result.count, 48 * 1024)
            let output = try XCTUnwrap(UIImage(data: result)?.cgImage)
            XCTAssertEqual(output.width, expectedWidth)
            XCTAssertEqual(max(output.width, output.height), 896)
        }
        let noisy = Data((0..<(1024 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 113) ^ ($0 >> 3)) })
        let bitmap = try XCTUnwrap(CGImage(width: 1024, height: 1024, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: 1024, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
            provider: try XCTUnwrap(CGDataProvider(data: noisy as CFData)), decode: nil, shouldInterpolate: false,
            intent: .defaultIntent))
        let bytes = try XCTUnwrap(UIImage(cgImage: bitmap).pngData())
        let result = try PhoneImagePreview.encode(try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil)))
        XCTAssertLessThanOrEqual(result.count, 48 * 1024)
        XCTAssertNotNil(UIImage(data: result))
    }

    @MainActor
    func testCacheCoalescesAndSeparatesEnvironments() async throws {
        let cache = ThreadImageCache()
        let first = ThreadImageRequest(environmentId: "A", threadId: "same", source: .file("file.png"))
        let second = ThreadImageRequest(environmentId: "B", threadId: "same", source: .file("file.png"))
        var calls = 0
        let fetch: () async throws -> Data = {
            calls += 1
            await Task.yield()
            return Data([UInt8(calls)])
        }
        let now = Date()
        async let a = cache.load(first, now: now, fetch: fetch)
        async let b = cache.load(first, now: now, fetch: fetch)
        let both = try await [a, b]
        XCTAssertEqual(both, [Data([1]), Data([1])])
        _ = try await cache.load(first, now: now.addingTimeInterval(3), fetch: fetch)
        _ = try await cache.load(second, now: now, fetch: fetch)
        XCTAssertEqual(calls, 2)
        _ = try await cache.load(first, now: now.addingTimeInterval(301), fetch: fetch)
        XCTAssertEqual(calls, 3)
        cache.remove(environmentId: "A")
        _ = try await cache.load(first, fetch: fetch)
        _ = try await cache.load(second, fetch: fetch)
        XCTAssertEqual(calls, 4)
        cache.discard(first)
        do {
            _ = try await cache.load(first) { Data(count: 48 * 1024 + 1) }
            XCTFail("Oversized reply accepted")
        } catch PreviewError.unavailable {}
        _ = try await cache.load(first, fetch: fetch)
        XCTAssertEqual(calls, 5)
    }
}
