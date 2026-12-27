import XCTest
@testable import WristThreads

final class ThreadHistoryTests: XCTestCase {
    private func messages(_ numbers: ClosedRange<Int>) -> [ConversationMessageRecord] {
        numbers.map { ConversationMessageRecord(id: String($0), role: "assistant", text: "Message \($0)",
                                                createdAt: nil, updatedAt: nil) }
    }

    func testLoadsBufferedRowsBeforeFollowingTheSnapshotCursor() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HistoryURLProtocol.self]
        let client = T3Client(session: URLSession(configuration: config))
        let env = DemoData.environments[0]
        let snapshot = try await client.fetchThreadDetail(for: env, threadId: "example")
        var history = ThreadHistory()
        history.refresh(snapshot, preservingPosition: false)
        XCTAssertEqual(history.visible.map(\.id), messages(4...9).map(\.id))
        XCTAssertTrue(history.hasOlder)
        XCTAssertFalse(history.needsPage)
        XCTAssertTrue(history.revealOlder())
        XCTAssertEqual(history.visible.first?.id, "3")
        XCTAssertTrue(history.needsPage)
        let cursor = try XCTUnwrap(history.cursor)
        let page = try await client.fetchThreadHistory(for: env, threadId: "example", cursor: cursor)
        try history.prepend(page, for: cursor)
        XCTAssertTrue(history.revealOlder())
        XCTAssertEqual(history.visible.map(\.id), messages(1...9).map(\.id))
        XCTAssertEqual(history.visible.first?.images.first?.source, .attachment("photo"))
        XCTAssertEqual(history.visible.first?.role, "user")
        XCTAssertEqual(history.visible.dropFirst().first?.role, "assistant")
        XCTAssertEqual(history.visible.dropFirst(2).first?.text, "Message 3")
        XCTAssertFalse(history.hasOlder)
    }

    func testNewSnapshotUpdatesTheLiveTailWithoutDroppingEarlierPages() throws {
        var history = ThreadHistory()
        history.refresh(LoadedThreadDetail(latestMessages: messages(7...12), historyCursor: "a", pendingRequest: nil),
                        preservingPosition: false)
        try history.prepend(ThreadHistoryPage(messages: messages(1...6), nextCursor: "b"), for: "a")
        XCTAssertTrue(history.revealOlder())
        var fresh = messages(8...13)
        fresh[4] = ConversationMessageRecord(id: "12", role: "assistant", text: "Edited", createdAt: nil, updatedAt: nil)
        history.refresh(LoadedThreadDetail(latestMessages: fresh, historyCursor: "new", pendingRequest: nil),
                        preservingPosition: true)
        XCTAssertEqual(history.visible.map(\.id), messages(1...13).map(\.id))
        XCTAssertEqual(history.visible.dropLast().last?.text, "Edited")
        XCTAssertEqual(history.cursor, "b")
        try history.prepend(ThreadHistoryPage(messages: messages(1...3), nextCursor: nil), for: "a")
        XCTAssertEqual(history.cursor, "b")
    }

    func testEmptyPagesAdvanceWithoutRepeatingOrLooping() throws {
        var history = ThreadHistory()
        history.refresh(LoadedThreadDetail(latestMessages: messages(7...12), historyCursor: "a", pendingRequest: nil),
                        preservingPosition: false)
        history.refresh(LoadedThreadDetail(latestMessages: messages(7...13), historyCursor: "rotated", pendingRequest: nil),
                        preservingPosition: true)
        try history.prepend(ThreadHistoryPage(messages: [], nextCursor: "b"), for: "a")
        history.refresh(LoadedThreadDetail(latestMessages: messages(7...13), historyCursor: "newer", pendingRequest: nil),
                        preservingPosition: true)
        XCTAssertEqual(history.cursor, "b")
        XCTAssertTrue(history.needsPage)
        XCTAssertThrowsError(try history.prepend(ThreadHistoryPage(messages: [], nextCursor: "b"), for: "b"))
        XCTAssertThrowsError(try history.prepend(ThreadHistoryPage(messages: [], nextCursor: "a"), for: "b"))
        XCTAssertEqual(history.cursor, "b")
        try history.prepend(ThreadHistoryPage(messages: messages(1...7), nextCursor: nil), for: "b")
        XCTAssertTrue(history.revealOlder())
        XCTAssertEqual(history.visible.map(\.id), messages(1...13).map(\.id))
        XCTAssertFalse(history.hasOlder)
    }

    func testLegacySnapshotAllowsPagingThroughAllLocalMessages() {
        var history = ThreadHistory()
        history.refresh(LoadedThreadDetail(latestMessages: messages(1...15), pendingRequest: nil),
                        preservingPosition: false)
        XCTAssertTrue(history.revealOlder())
        XCTAssertEqual(history.visible.first?.id, "4")
        XCTAssertTrue(history.revealOlder())
        XCTAssertEqual(history.visible.first?.id, "1")
        XCTAssertFalse(history.revealOlder())
        XCTAssertFalse(history.hasOlder)
    }
}

private final class HistoryURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-t3-orchestration-protocol"), "2")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "DPoP"))
        let response: String
        if url.path == "/api/orchestration/threads/example/bounded" {
            let rows = (3...9).map { #"{"id":"\#($0)","role":"assistant","text":"Message \#($0)"}"# }
            response = """
            {"snapshotSequence":87,"historyCursor":"older_1-2","hasMoreHistory":true,
             "projection":{"messages":[\(rows.joined(separator: ","))]}}
            """
        } else {
            XCTAssertEqual(url.path, "/api/orchestration/threads/example/history")
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(params?.first { $0.name == "view" }?.value, "conversation")
            XCTAssertEqual(params?.first { $0.name == "cursor" }?.value, "older_1-2")
            response = """
            {"snapshotSequence":88,"hasMoreHistory":false,"nextCursor":null,"items":[
              {"item":{"type":"user_message","messageId":"1","id":"turn-1","text":"",
                "attachments":[{"type":"image","id":"photo"}]}},
              {"item":{"type":"reasoning","text":"hidden"}},
              {"item":{"type":"assistant_message","messageId":"empty","text":" "}},
              {"item":{"type":"assistant_message","messageId":"2","text":"Reply"}},
              {"item":{"type":"assistant_message","messageId":"3","text":"Overlap"}}
            ]}
            """
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
