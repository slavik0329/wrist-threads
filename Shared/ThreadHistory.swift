import Foundation

extension ConversationMessageRecord {
    var isConversationMessage: Bool {
        (role == "user" || role == "assistant") &&
            (!images.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

/// The history endpoint returns chronological projected turn items, including
/// non-message events even when the server filters out tool activity.
struct ThreadHistoryPage: Decodable, Sendable {
    let messages: [ConversationMessageRecord]
    let nextCursor: String?

    private struct Entry: Decodable {
        let message: ConversationMessageRecord?
        enum Keys: CodingKey { case item, type, messageId }

        init(from decoder: Decoder) throws {
            let item = try decoder.container(keyedBy: Keys.self).superDecoder(forKey: .item)
            let fields = try item.container(keyedBy: Keys.self)
            let role: String
            switch try fields.decode(String.self, forKey: .type) {
            case "user_message": role = "user"
            case "assistant_message": role = "assistant"
            default: message = nil; return
            }
            let id = try fields.decode(String.self, forKey: .messageId)
            message = try ConversationMessageRecord(from: item, id: id, role: role)
        }
    }

    private enum Keys: CodingKey { case items, nextCursor, hasMoreHistory }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        messages = try c.decode([Entry].self, forKey: .items).compactMap(\.message).filter(\.isConversationMessage)
        nextCursor = try c.decode(Bool.self, forKey: .hasMoreHistory)
            ? c.decode(String.self, forKey: .nextCursor) : nil
    }

    init(messages: [ConversationMessageRecord], nextCursor: String?) {
        self.messages = messages
        self.nextCursor = nextCursor
    }
}

/// Owned by one open thread. Only reveal another batch when the reader reaches
/// the start, even if the server returned a much larger page.
struct ThreadHistory {
    static let batchSize = 6
    private var messages: [ConversationMessageRecord] = []
    private var start = 0
    private(set) var cursor: String?
    private var consumedCursors: Set<String> = []

    var visible: ArraySlice<ConversationMessageRecord> { messages[start...] }
    var hasOlder: Bool { start > 0 || cursor != nil }
    var needsPage: Bool { start == 0 && cursor != nil }

    mutating func refresh(_ detail: LoadedThreadDetail, preservingPosition: Bool) {
        let fresh = detail.latestMessages
        // A running thread gets a new bounded snapshot every few seconds.
        // Replace the overlapping tail, retaining the older pages and their cursor.
        if preservingPosition, let first = fresh.first, let previous = visible.first,
           let overlap = messages.firstIndex(where: { $0.id == first.id }) {
            messages.replaceSubrange(overlap..., with: fresh)
            start = messages.firstIndex(where: { $0.id == previous.id }) ?? max(0, messages.count - Self.batchSize)
            // A refresh can rotate the snapshot token while an older page is
            // in flight. Keep the cursor for the same leading message, including
            // progress past pages that contained only activity.
            if overlap == 0, consumedCursors.isEmpty, cursor == nil || detail.historyCursor == nil {
                cursor = detail.historyCursor
            }
        } else {
            messages = fresh
            start = max(0, messages.count - Self.batchSize)
            cursor = detail.historyCursor
            consumedCursors.removeAll()
        }
    }

    mutating func prepend(_ page: ThreadHistoryPage, for requested: String) throws {
        guard requested == cursor else { return }
        if let next = page.nextCursor, next.isEmpty || next == requested || consumedCursors.contains(next) {
            throw T3ClientError.decoding("History cursor did not advance.")
        }
        consumedCursors.insert(requested)
        cursor = page.nextCursor
        var seen = Set(messages.map(\.id))
        let older = page.messages.filter { seen.insert($0.id).inserted }
        messages.insert(contentsOf: older, at: 0)
        start += older.count
    }

    mutating func revealOlder() -> Bool {
        guard start > 0 else { return false }
        start = max(0, start - Self.batchSize)
        return true
    }
}
