import Foundation

struct ThreadImage: Hashable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        case attachment(String)
        case file(String)
        case tool(itemId: String, index: Int)
    }

    let source: Source
    let label: String

    static func localPath(_ path: String, alt: String = "") -> Self? {
        guard isLocalImage(path) else { return nil }
        let caption = alt.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(source: .file(path), label: caption.isEmpty ? (path as NSString).lastPathComponent : caption)
    }

    static func isLocalImage(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("//"),
              !path.contains("\\"), !path.contains(":"), !path.contains("\0"),
              !path.split(separator: "/").contains("..") else { return false }
        return ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "avif"].contains(
            (path as NSString).pathExtension.lowercased()
        )
    }

    static func markdown(_ url: URL, alt: String) -> Self? {
        guard url.scheme == nil || url.isFileURL, url.host == nil || url.host == "",
              url.user == nil, url.port == nil else { return nil }
        return localPath(url.path(percentEncoded: false), alt: alt)
    }
}

/// Only these typed resources cross the phone bridge. Signed URLs stay on the phone.
struct ThreadImageRequest: Codable, Hashable, Sendable {
    static let maxReplyBytes = 48 * 1024
    let environmentId: String
    let threadId: String
    let source: ThreadImage.Source

    func assetPayload() throws -> [String: Any] {
        guard !environmentId.isEmpty, !threadId.isEmpty else { throw PreviewError.unavailable }
        let resource: [String: Any]
        switch source {
        case .attachment(let id):
            guard !id.isEmpty, id.utf8.count <= 256 else { throw PreviewError.unavailable }
            resource = ["_tag": "attachment", "attachmentId": id]
        case .file(let path):
            guard ThreadImage.isLocalImage(path) else { throw PreviewError.unavailable }
            resource = ["_tag": "media-file", "threadId": threadId, "path": path]
        case .tool(let itemId, let index):
            guard !itemId.isEmpty, (0..<8).contains(index) else { throw PreviewError.unavailable }
            resource = ["_tag": "tool-output-image", "threadId": threadId, "itemId": itemId, "index": index]
        }
        return ["resource": resource]
    }
}

enum PreviewError: LocalizedError {
    case unavailable, tooLarge, updatePhone
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Image unavailable"
        case .tooLarge: return "Image too large"
        case .updatePhone: return "Update WristThreads on iPhone"
        }
    }
}

extension ConversationMessageRecord {
    private enum Keys: String, CodingKey { case id, createdBy, role, text, createdAt, updatedAt, attachments, context }
    private struct Context: Decodable { let records: [Attachment] }

    // A future attachment type or a malformed record must not hide the conversation.
    private struct Attachment: Decodable {
        let image: ThreadImage?
        enum Keys: String, CodingKey { case type, kind, id, attachmentId, name, mimeType }
        init(from decoder: Decoder) throws {
            let values = try? decoder.container(keyedBy: Keys.self)
            func string(_ key: Keys) -> String? { try? values?.decode(String.self, forKey: key) }
            guard (string(.type) ?? string(.kind)) == "image",
                  let id = string(.id) ?? string(.attachmentId), !id.isEmpty, id.utf8.count <= 256,
                  string(.mimeType)?.lowercased().hasPrefix("image/") != false else {
                image = nil
                return
            }
            image = ThreadImage(source: .attachment(id), label: string(.name) ?? "Image")
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        try self.init(from: decoder, id: c.decode(String.self, forKey: .id), role: c.decode(String.self, forKey: .role))
    }

    // History turn items carry messageId and type instead of the snapshot's id and role.
    init(from decoder: Decoder, id: String, role: String) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.id = id
        self.role = role
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        let attachments = (try? c.decodeIfPresent([Attachment].self, forKey: .attachments)) ?? []
        let context = try? c.decodeIfPresent(Context.self, forKey: .context)
        var seen = Set<ThreadImage.Source>()
        images = (attachments + (context?.records ?? [])).compactMap(\.image).filter { seen.insert($0.source).inserted }
    }
}

/// Decode only image descriptors. Never retain base64 output or expand an omitted tool result.
struct ToolImageOutput: Decodable {
    private struct Block: Decodable {
        let isImage: Bool
        enum Keys: String, CodingKey { case type, source, mimeType, media_type }
        init(from decoder: Decoder) throws {
            // The server indexes only supported image blocks, not all output blocks.
            guard let c = try? decoder.container(keyedBy: Keys.self),
                  (try? c.decode(String.self, forKey: .type)) == "image" else {
                isImage = false
                return
            }
            let mime: String?
            if let source = try? c.nestedContainer(keyedBy: Keys.self, forKey: .source) {
                mime = (try? source.decode(String.self, forKey: .type)) == "base64"
                    ? try? source.decode(String.self, forKey: .media_type) : nil
            } else {
                mime = try? c.decode(String.self, forKey: .mimeType)
            }
            isImage = ["image/jpeg", "image/png", "image/webp", "image/gif"].contains(mime?.lowercased() ?? "")
        }
    }
    private struct Content: Decodable { let content: [Block] }
    let count: Int
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        let blocks = (try? value.decode([Block].self)) ?? (try? value.decode(Content.self).content)
        if let blocks {
            count = min(8, blocks.filter(\.isImage).count)
        } else {
            count = try value.decode(Block.self).isImage ? 1 : 0
        }
    }
}

@MainActor
final class ThreadImageCache {
    private struct Entry {
        let data: Data
        let fetched: Date
    }
    private var images: [ThreadImageRequest: Entry] = [:]
    private var pending: [ThreadImageRequest: Task<Data, Error>] = [:]

    func load(_ request: ThreadImageRequest, now: Date = Date(),
              fetch: @escaping () async throws -> Data) async throws -> Data {
        if let entry = images[request], now.timeIntervalSince(entry.fetched) < 300 { return entry.data }
        if let existing = pending[request] { return try await existing.value }
        let task = Task {
            let data = try await fetch()
            try Task.checkCancellation()
            guard !data.isEmpty, data.count <= ThreadImageRequest.maxReplyBytes else { throw PreviewError.unavailable }
            return data
        }
        pending[request] = task
        defer { if !task.isCancelled { pending[request] = nil } }
        let data = try await task.value
        guard !task.isCancelled else { throw CancellationError() }
        // At most 1.5 MiB of compressed images, never written to UserDefaults.
        if images.count >= 32, let oldest = images.min(by: { $0.value.fetched < $1.value.fetched }) {
            images[oldest.key] = nil
        }
        images[request] = Entry(data: data, fetched: now)
        return data
    }

    func discard(_ request: ThreadImageRequest) { images[request] = nil }

    func remove(environmentId: String) {
        images = images.filter { $0.key.environmentId != environmentId }
        for key in pending.keys where key.environmentId == environmentId {
            pending.removeValue(forKey: key)?.cancel()
        }
    }
}
