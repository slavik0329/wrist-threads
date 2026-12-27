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

extension RequestDraftTests {
    func testOmittedCustomAnswerFlagAndExplicitOptOut() throws {
        let item = """
        {"type":"user_input_request","requestId":"r","questions":[
          {"id":"env","header":"Target","question":"Where?","options":[{"label":"Local","description":"This machine"}]},
          {"id":"choice","question":"Only?","options":[{"label":"Yes"}],"allowCustomAnswer":false},
          {"id":"multi","question":"What?","options":[{"label":"One"}],"multiSelect":true}
        ]}
        """
        let request = try XCTUnwrap(detail(items: item, kind: "user_input").pendingRequest)
        guard case .userInput(let questions) = request.kind else { return XCTFail() }
        XCTAssertEqual(questions[0].header, "Target")
        XCTAssertEqual(questions[0].options.first?.description, "This machine")
        XCTAssertTrue(questions[0].acceptsText)
        XCTAssertFalse(questions[1].acceptsText)
        var draft = QuestionDraft()
        draft.select("Local", for: questions[0])
        draft.setText("Remote", for: questions[0])
        draft.setText("Other", for: questions[1])
        XCTAssertNil(draft.answer(for: questions[1]))
        draft.select("Yes", for: questions[1])
        draft.select("One", for: questions[2])
        draft.setText("Two", for: questions[2])
        let answers = try XCTUnwrap(draft.answers(for: questions))
        XCTAssertEqual(answers["env"] as? String, "Remote")
        XCTAssertEqual(answers["choice"] as? String, "Yes")
        XCTAssertEqual(answers["multi"] as? [String], ["One", "Two"])
    }

    func testReplyDispatchAndQueueCancellation() throws {
        let model = ModelSelectionRecord(instanceId: "codex", provider: "codex", model: "gpt-5.4")
        for (delivery, expected) in [
            (ReplyDelivery.start, ["type": "start_immediately"]),
            (.steer(runId: "run-2"), ["type": "steer_active", "targetRunId": "run-2"]),
            (.queue, ["type": "queue_after_active"])
        ] {
            let command = T3Commands.sendMessage(threadId: "t", text: "Wait", delivery: delivery, modelSelection: model)
            let wire = try T3Commands.decodeFromJSONString(T3Commands.encodeToJSONString(command))
            XCTAssertEqual(wire["dispatchMode"] as? [String: String], expected)
            XCTAssertEqual(wire["explicitQueue"] as? Bool, delivery == .queue ? true : nil)
            XCTAssertEqual((wire["modelSelection"] as? [String: String])?["model"], model.model)
            XCTAssertEqual(wire["text"] as? String, "Wait")
        }
        let cancel = T3Commands.cancelQueuedReply(threadId: "t", runId: "pending")
        XCTAssertEqual(cancel["type"] as? String, "queued-run.cancel")
        XCTAssertEqual(cancel["runId"] as? String, "pending")
    }

    func testPendingRepliesInServerOrderAreSeparateFromHistory() throws {
        let json = """
        {"runs":[
          {"id":"r3","userMessageId":"m3","status":"queued","ordinal":3,"queuePosition":1},
          {"id":"r2","userMessageId":"m2","status":"queued","ordinal":2,"queuePosition":2},
          {"id":"r4","userMessageId":"m4","status":"queued"},
          {"id":"r5","userMessageId":"m5","status":"queued"}],
         "messages":[{"id":"m1","role":"assistant","text":"Thinking"},
                     {"id":"m2","role":"user","text":"Next"},
                     {"id":"m3","role":"user","text":"First"},
                     {"id":"m4","role":"user","createdBy":"system","text":"Notification"}]}
        """
        let detail = T3Client.extractDetail(from: try JSONDecoder().decode(ThreadProjection.self, from: Data(json.utf8)))
        XCTAssertEqual(detail.latestMessages.map(\.id), ["m1"])
        XCTAssertEqual(detail.queuedReplies, [.init(id: "r3", text: "First"), .init(id: "r2", text: "Next")])
    }

    @MainActor
    func testOnlyAcceptedActionsSignalSuccessOnce() async throws {
        let store = EnvironmentStore(isDemo: true)
        var confirmations: [String] = []
        let approval = try XCTUnwrap(store.needsYouThreads.first { $0.shell.pendingRuntimeRequest?.isQuestion == false })
        let question = try XCTUnwrap(store.needsYouThreads.first { $0.shell.pendingRuntimeRequest?.isQuestion == true })
        let running = try XCTUnwrap(store.runningThreads.first)
        try await store.respondApproval(approval, requestId: "req-deploy", decision: "accept") {
            confirmations.append("approval")
        }
        try await store.respondUserInput(question, requestId: "req-migration", answers: ["q-1": "Dry run"]) {
            confirmations.append("answer")
        }
        try await store.sendMessage(running, text: "Next", delivery: .queue) { confirmations.append("queue") }
        try await store.sendMessage(running, text: "  ", delivery: .queue) { XCTFail("Empty message acknowledged") }
        do {
            try await store.sendMessage(running, text: "Late", delivery: .steer(runId: "old")) {
                XCTFail("Rejected message acknowledged")
            }
            XCTFail("Expected a stale run error")
        } catch RPCError.serverFailure {}
        XCTAssertEqual(confirmations, ["approval", "answer", "queue"])
    }

    @MainActor
    func testSteerIsBoundToCurrentRunAndCompletionTriggersReload() async throws {
        let store = EnvironmentStore(isDemo: true)
        let running = try XCTUnwrap(store.runningThreads.first)
        let run = try XCTUnwrap(running.shell.steerableRunId)
        XCTAssertNil(store.needsYouThreads.first?.shell.steerableRunId)
        XCTAssertFalse(try XCTUnwrap(store.readyThreads.first).shell.needsDeliveryChoice)
        try await store.sendMessage(running, text: "Next", delivery: .queue)
        let queued = try await store.loadThreadDetail(for: running)
        let pending = try XCTUnwrap(queued.queuedReplies.first)
        try await store.cancelQueuedReply(pending, in: running)
        let cleared = try await store.loadThreadDetail(for: running)
        XCTAssertTrue(cleared.queuedReplies.isEmpty)
        try await store.sendMessage(running, text: "Now", delivery: .steer(runId: run))
        let initial = running.shell.detailRefreshKey
        let complete = try JSONDecoder().decode(ThreadShell.self, from: Data("""
        {"id":"\(running.threadId)","projectId":"p-watch","title":"Test","status":"completed","updatedAt":"now","createdAt":"then"}
        """.utf8))
        store.applySnapshot(.init(schemaVersion: nil, snapshotSequence: 101, projects: [], threads: [complete],
                                  archivedThreads: nil), environmentId: running.environmentId)
        XCTAssertNotEqual(initial, store.thread(for: running.id)?.shell.detailRefreshKey)
        do {
            try await store.sendMessage(running, text: "Late", delivery: .steer(runId: run))
            XCTFail("An old steer must not become a new turn.")
        } catch RPCError.serverFailure {}
    }
}
