import XCTest
@testable import WristThreads

final class RequestDraftTests: XCTestCase {
    private func detail(items: String, kind: String = "command", status: String = "pending") throws -> LoadedThreadDetail {
        let json = """
        {"runtimeRequests":[{"id":"r","kind":"\(kind)","status":"\(status)","createdAt":"now"}],
         "turnItems":[\(items)]}
        """
        return T3Client.extractDetail(from: try JSONDecoder().decode(ThreadProjection.self, from: Data(json.utf8)))
    }

    func testOnlyActualDecisionsAndFullPromptArePresented() throws {
        let prefix = String(repeating: "long/path/", count: 20)
        for suffix in ["staging", "production"] {
            let item = """
            {"type":"approval_request","requestId":"r","status":"pending","prompt":"\(prefix)\(suffix)",
             "reason":"Deploy service","options":[{"decision":"cancel","label":"Cancel","warning":"Stops run"}]}
            """
            let request = try XCTUnwrap(detail(items: item).pendingRequest)
            XCTAssertEqual(request.kind, .approval(prompt: prefix + suffix, reason: "Deploy service", options: [
                ApprovalOptionRecord(decision: "cancel", label: "Cancel", warning: "Stops run")
            ]))
            XCTAssertNil(try detail(items: item, status: "completed").pendingRequest)
            XCTAssertNil(try detail(items: item, kind: "user_input").pendingRequest)
        }
    }

    func testUnresolvedRequestsNeverSynthesizeApprovals() throws {
        for item in [
            "",
            #"{"type":"approval_request","requestId":"r","prompt":"deploy"}"#,
            #"{"type":"approval_request","requestId":"r","options":[{"decision":"accept","label":"Yes"}]}"#,
            #"{"type":"approval_request","requestId":"other","status":"pending","prompt":"deploy","options":[{"decision":"accept","label":"Yes"}]}"#
        ] {
            let result = try detail(items: item)
            XCTAssertTrue(result.hasUnresolvedRequest)
            XCTAssertNil(result.pendingRequest)
        }
        XCTAssertNil(try detail(items: "", kind: "user_input").pendingRequest)
    }

    func testGroupedAnswersPreserveTypesAndEditsOnRetry() throws {
        let item = """
        {"type":"user_input_request","requestId":"r","questions":[
          {"id":"target","question":"Where?","options":[{"label":"Local","value":"dev"}],"allowCustomAnswer":true},
          {"id":"checks","question":"Checks?","multiSelect":true,"options":[{"label":"A"},{"label":"B"}]},
          {"id":"note","question":"Note?","options":[]}
        ]}
        """
        let request = try XCTUnwrap(detail(items: item, kind: "user_input").pendingRequest)
        guard case .userInput(let questions) = request.kind else { return XCTFail("Expected questions") }
        var draft = QuestionDraft()
        draft.select("dev", for: questions[0])
        draft.select("A", for: questions[1])
        draft.select("B", for: questions[1])
        draft.setText("   ", for: questions[2])
        XCTAssertNil(draft.answers(for: questions))
        draft.setText("  Ready  ", for: questions[2])
        let command = T3Commands.respondUserInput(threadId: "t", requestId: request.requestId,
                                                  answers: try XCTUnwrap(draft.answers(for: questions)))
        let wire = try T3Commands.decodeFromJSONString(T3Commands.encodeToJSONString(command))
        XCTAssertEqual(wire["requestId"] as? String, "r")
        let answers = try XCTUnwrap(wire["answers"] as? [String: Any])
        XCTAssertEqual(answers["target"] as? String, "dev")
        XCTAssertEqual(answers["checks"] as? [String], ["A", "B"])
        XCTAssertEqual(answers["note"] as? String, "Ready")

        draft.select("A", for: questions[1])
        draft.setText("remote", for: questions[0])
        XCTAssertFalse(draft.isSelected("dev", for: questions[0]))
        XCTAssertEqual(draft.answer(for: questions[0]) as? String, "remote")
        draft.select("dev", for: questions[0])
        XCTAssertEqual(draft.text(for: questions[0]), "")
        XCTAssertEqual(draft.answers(for: questions)?["checks"] as? [String], ["B"])
        XCTAssertEqual(draft.text(for: questions[2]), "  Ready  ")
        var requiredPair = questions[1]
        requiredPair.minSelections = 2
        XCTAssertNil(draft.answer(for: requiredPair))
        draft.select("A", for: requiredPair)
        XCTAssertEqual(draft.answer(for: requiredPair) as? [String], ["B", "A"])
    }

    func testReplyFailureDuplicateAndDelayedSuccess() {
        var draft = ReplyDraft()
        draft.text = "  Hello "
        XCTAssertEqual(draft.beginSend(), "Hello")
        XCTAssertNil(draft.beginSend())
        draft.finishSend(accepted: false)
        XCTAssertEqual(draft.text, "  Hello ")
        XCTAssertEqual(draft.beginSend(), "Hello")
        draft.text = "Edited while sending"
        draft.finishSend(accepted: true)
        XCTAssertEqual(draft.text, "Edited while sending")
        XCTAssertEqual(draft.beginSend(), "Edited while sending")
        draft.finishSend(accepted: true)
        XCTAssertEqual(draft.text, "")
        XCTAssertNil(draft.beginSend())
    }
}
