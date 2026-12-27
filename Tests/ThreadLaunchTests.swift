import XCTest
@testable import WristThreads

final class ThreadLaunchTests: XCTestCase {
    private let model = ModelSelectionRecord(instanceId: "codex-personal", provider: "codex", model: "gpt-5.4")

    func testLaunchCarriesFirstMessageAndProjectInOneRequest() throws {
        let launch = try ThreadLaunch(
            environmentId: "my-mac", projectId: "p-watch", text: "  Fix  sync\nplease 🕰️  ", model: model
        )
        let json = try T3Commands.encodeToJSONString(launch.payload)
        let payload = try T3Commands.decodeFromJSONString(json)
        XCTAssertEqual(payload["threadId"] as? String, launch.threadId)
        XCTAssertEqual(payload["commandId"] as? String, launch.commandId)
        XCTAssertEqual(payload["projectId"] as? String, "p-watch")
        XCTAssertEqual(payload["title"] as? String, "Fix sync please 🕰️")
        XCTAssertEqual(payload["generateTitle"] as? Bool, true)
        XCTAssertEqual(payload["creationSource"] as? String, "mobile")
        XCTAssertEqual(payload["runtimeMode"] as? String, "full-access")
        XCTAssertEqual(payload["interactionMode"] as? String, "default")
        XCTAssertEqual(payload["workspaceStrategy"] as? [String: String], ["type": "root"])
        XCTAssertEqual(payload["modelSelection"] as? [String: String], ["instanceId": "codex-personal", "model": "gpt-5.4"])
        let message = try XCTUnwrap(payload["initialMessage"] as? [String: Any])
        XCTAssertEqual(message["messageId"] as? String, launch.messageId)
        XCTAssertEqual(message["text"] as? String, "Fix  sync\nplease 🕰️")
        XCTAssertEqual((message["attachments"] as? [Any])?.count, 0)
    }

    func testEmptyPromptAndMissingModelCannotLaunch() {
        XCTAssertThrowsError(try ThreadLaunch(environmentId: "e", projectId: "p", text: " \n ", model: model))
        XCTAssertThrowsError(try ThreadLaunch(environmentId: "e", projectId: "p", text: "Hi", model: nil))
        let invalid = ModelSelectionRecord(instanceId: nil, provider: nil, model: "unknown")
        XCTAssertThrowsError(try ThreadLaunch(environmentId: "e", projectId: "p", text: "Hi", model: invalid))
    }

    func testUnchangedRetryPreservesIDsAndFullPrompt() throws {
        let text = String(repeating: "👩🏽‍💻", count: 90)
        let first = try ThreadLaunch(environmentId: "e", projectId: "p", text: text, model: model)
        XCTAssertEqual(first.title.count, 72)
        XCTAssertEqual(first.text, text)
        let retry = try ThreadLaunch(environmentId: "e", projectId: "p", text: " " + text, model: model, retrying: first)
        XCTAssertEqual(retry.commandId, first.commandId)
        XCTAssertEqual(retry.threadId, first.threadId)
        XCTAssertEqual(retry.messageId, first.messageId)

        let reselected = ModelSelectionRecord(instanceId: "codex-personal", provider: nil, model: "gpt-5.4")
        let same = try ThreadLaunch(environmentId: "e", projectId: "p", text: text, model: reselected, retrying: first)
        XCTAssertEqual(same.commandId, first.commandId)
        let edited = try ThreadLaunch(environmentId: "e", projectId: "p", text: "Changed", model: model, retrying: retry)
        XCTAssertNotEqual(edited.commandId, first.commandId)
        XCTAssertNotEqual(edited.threadId, first.threadId)
        XCTAssertNotEqual(edited.messageId, first.messageId)
        let moved = try ThreadLaunch(environmentId: "other", projectId: "p", text: text, model: model, retrying: first)
        XCTAssertNotEqual(moved.threadId, first.threadId)
    }

    func testRelayRequiresMatchingReceiptAndDropsProjection() throws {
        let response = Data(#"{"threadId":"t","projection":{"runs":[]},"resumed":false,"sequence":123}"#.utf8)
        let receipt = try ThreadLaunchReceipt.decode(response, expectedThreadId: "t")
        XCTAssertEqual(receipt.sequence, 123)
        let relayed = try JSONEncoder().encode(receipt)
        XCTAssertFalse(String(decoding: relayed, as: UTF8.self).contains("projection"))
        XCTAssertEqual(try ThreadLaunchReceipt.decode(relayed, expectedThreadId: "t").threadId, "t")
        XCTAssertThrowsError(try ThreadLaunchReceipt.decode(response, expectedThreadId: "other"))
        XCTAssertThrowsError(try ThreadLaunchReceipt.decode(nil, expectedThreadId: "t"))
        XCTAssertThrowsError(try ThreadLaunchReceipt.decode(Data(#"{"ok":true}"#.utf8), expectedThreadId: "t"))
    }

    @MainActor
    func testProjectPickerIncludesEmptyProjectsAndRespectsMachineFilter() async throws {
        let store = EnvironmentStore(isDemo: true)
        let snapshot = try JSONDecoder().decode(ShellSnapshotResponse.self, from: Data("""
        {
          "snapshotSequence": 100,
          "projects": [
            {"id":"a","title":"App"},
            {"id":"old","title":"Old","archivedAt":"2026-10-12T00:00:00Z"},
            {"id":"p","title":"Pinned","pinnedAt":"2026-10-11T00:00:00Z",
             "defaultModelSelection":{"instanceId":"codex-personal","model":"gpt-5.4"}}
          ],
          "threads": []
        }
        """.utf8))
        store.applySnapshot(snapshot, environmentId: "env-mac")
        XCTAssertEqual(store.newThreadEnvironments.count, 2)
        store.selectedEnvironmentId = "env-mac"
        XCTAssertEqual(store.newThreadEnvironments.map(\.id), ["env-mac"])
        let projects = try XCTUnwrap(store.projectsByEnv["env-mac"])
        XCTAssertEqual(projects.map(\.id), ["p", "a"])
        XCTAssertEqual(store.suggestedModel(for: projects[0], environmentId: "env-mac")?.resolvedInstanceId, "codex-personal")
        XCTAssertNil(store.suggestedModel(for: projects[1], environmentId: "env-mac"))

        for projectId in ["old", "p-db"] {
            let invalid = try ThreadLaunch(environmentId: "env-mac", projectId: projectId, text: "Hi", model: model)
            do {
                _ = try await store.startThread(invalid)
                XCTFail("Archived or other-machine project accepted")
            } catch {
                XCTAssertTrue(store.allThreads.isEmpty)
            }
        }
        let first = try ThreadLaunch(environmentId: "env-mac", projectId: "a", text: "Hi", model: model)
        _ = try await store.startThread(first)
        XCTAssertEqual(store.allThreads.map(\.threadId), [first.threadId])
        let stale = ShellSnapshotResponse(schemaVersion: nil, snapshotSequence: 99, projects: [], threads: [], archivedThreads: nil)
        store.applySnapshot(stale, environmentId: "env-mac")
        XCTAssertEqual(store.allThreads.map(\.threadId), [first.threadId])
    }

    @MainActor
    func testDemoLaunchOpensCorrectThreadOnceWithItsOwnMessage() async throws {
        let store = EnvironmentStore(isDemo: true)
        let project = try XCTUnwrap(store.projectsByEnv["env-mac"]?.first { $0.id == "p-web" })
        XCTAssertEqual(store.suggestedModel(for: project, environmentId: "env-mac")?.model, "gpt-5.4")
        let launch = try ThreadLaunch(environmentId: "env-mac", projectId: project.id, text: "Run tests", model: model)
        let before = store.allThreads.count
        let id = try await store.startThread(launch)
        let repeated = try await store.startThread(launch)
        XCTAssertEqual(id, repeated)
        XCTAssertEqual(store.allThreads.count, before + 1)
        let thread = try XCTUnwrap(store.thread(for: id))
        XCTAssertEqual(thread.environmentId, "env-mac")
        XCTAssertEqual(thread.projectTitle, "web-app")
        XCTAssertEqual(thread.shell.modelSelection, model)
        XCTAssertEqual(thread.bucket, .running)
        XCTAssertEqual(thread.shell.latestVisibleMessage?.text, "Run tests")
        let detail = try await store.loadThreadDetail(for: thread)
        XCTAssertTrue(detail.latestMessages.isEmpty, "Demo fallback must not replace the actual first message.")
    }
}

extension ThreadLaunchTests {
    func testEffortAndWorktreeRelay() throws {
        let config = Data(#"""
        {"providers":[{"instanceId":"personal","driver":"codex","models":[
          {"slug":"a","capabilities":{"optionDescriptors":[
            {"type":"select","id":"serviceTier","options":[{"id":"fast"}]},
            {"type":"select","id":"reasoningEffort","options":[{"id":"high","label":"High"}]}]}},
          {"slug":"b","capabilities":null}]}]}
        """#.utf8)
        let models = T3Commands.parseAvailableModels(from: config)
        let catalog = try JSONDecoder().decode([AvailableModel].self, from: JSONEncoder().encode(models))
        let effort = try XCTUnwrap(catalog.first?.effort)
        XCTAssertEqual(effort.options.map(\.label), ["High"])
        XCTAssertNil(catalog.last?.effort)
        let original = try JSONDecoder().decode(ModelSelectionRecord.self, from: Data(
            #"{"instanceId":"personal","model":"a","options":[{"id":"fast","value":true},{"id":"reasoningEffort","value":"low"}]}"#.utf8))
        let changed = original.settingEffort("high", for: effort)
        XCTAssertEqual(changed.settingEffort(nil, for: effort).options, [ModelOption(id: "fast", value: .flag(true))])
        func launch(_ selection: ModelSelectionRecord, _ workspace: ThreadLaunch.Workspace, _ retry: ThreadLaunch? = nil) throws -> ThreadLaunch {
            try ThreadLaunch(environmentId: "e", projectId: "p", text: "Go", model: selection, workspace: workspace, retrying: retry)
        }
        let root = try launch(original, .current)
        let tree = try launch(original, .worktree, root)
        let updated = try launch(changed, .worktree, tree)
        XCTAssertNotEqual(root.commandId, tree.commandId)
        XCTAssertNotEqual(tree.commandId, updated.commandId)
        XCTAssertEqual(try launch(changed, .worktree, updated).commandId, updated.commandId)
        XCTAssertEqual(updated.payload["runtimeMode"] as? String, "full-access")
        XCTAssertEqual(updated.payload["workspaceStrategy"] as? [String: String], ["type":"worktree", "baseRef":"HEAD"])
        let reply = T3Commands.sendMessage(threadId: "t", text: "Go", delivery: .start, modelSelection: changed)
        for payload in [updated.payload, reply] {
            let json = try JSONSerialization.data(withJSONObject: XCTUnwrap(payload["modelSelection"]))
            XCTAssertEqual(try JSONDecoder().decode(ModelSelectionRecord.self, from: json), changed)
        }
    }
}

extension ThreadLaunchTests {
    @MainActor
    func testRecentUsesVisitsAcrossVisibleMachinesAndExcludesNoProject() async throws {
        let store = EnvironmentStore(isDemo: true)
        let snap = try JSONDecoder().decode(ShellSnapshotResponse.self, from: Data("""
        {"snapshotSequence":100,
         "projects":[{"id":"s","title":"No project","workspaceRoot":"/home/user/.t3/scratch"},
                     {"id":"p","title":"App"},{"id":"r","title":"Repository"},
                     {"id":"a","title":"Archived","archivedAt":"2026-12-26"}],
         "threads":[
          {"id":"t1","title":"Active","projectId":"p","status":"running","createdAt":"then","updatedAt":"2026-12-25T12:00:00Z","lastVisitedAt":"2026-12-20T12:00:00Z"},
          {"id":"t2","title":"Visited","projectId":"r","status":"completed","createdAt":"then","updatedAt":"2026-12-21T12:00:00Z","lastVisitedAt":"2026-12-21T12:00:00Z"},
          {"id":"t3","title":"Old","projectId":"a","status":"completed","createdAt":"then","updatedAt":"then","lastVisitedAt":"2026-12-25T12:00:00Z"},
          {"id":"t4","title":"Scratch","projectId":"s","status":"completed","createdAt":"then","updatedAt":"then","lastVisitedAt":"2026-12-26T12:00:00Z"}]}
        """.utf8))
        store.applySnapshot(snap, environmentId: "env-mac")
        XCTAssertEqual(store.projectsByEnv["env-mac"]?.map(\.id), ["p", "r"])
        XCTAssertEqual(store.lastViewedProject?.project?.id, "r")
        let later = try XCTUnwrap(T3DateParser.parse("2026-12-27T12:00:00Z"))
        store.recordVisit(projectId: "p", environmentId: "env-mac", at: later)
        store.recordVisit(projectId: "s", environmentId: "env-mac", at: later.addingTimeInterval(1))
        XCTAssertEqual(store.lastViewedProject?.project?.id, "p")
        store.recordVisit(projectId: "p-db", environmentId: "env-linux", at: later.addingTimeInterval(2))
        XCTAssertEqual(store.lastViewedProject?.environmentId, "env-linux")
        store.selectedEnvironmentId = "env-mac"
        XCTAssertEqual(store.lastViewedProject?.project?.id, "p")
    }

    @MainActor
    func testNoProjectCanLaunchWithoutAnExistingProject() async throws {
        let store = EnvironmentStore(isDemo: true)
        store.selectedEnvironmentId = "env-mac"
        store.applySnapshot(.init(schemaVersion: nil, snapshotSequence: 100, projects: [], threads: [],
                                  archivedThreads: nil), environmentId: "env-mac")
        let id = try await store.ensureScratchProject(environmentId: "env-mac")
        let launch = try ThreadLaunch(environmentId: "env-mac", projectId: id, text: "Hello", model: model)
        XCTAssertEqual(launch.payload["workspaceStrategy"] as? [String: String], ["type": "root"])
        let threadId = try await store.startThread(launch)
        XCTAssertEqual(store.thread(for: threadId)?.projectTitle, "No Project")
        store.recordVisit(threadId: threadId)
        XCTAssertNil(store.lastViewedProject)
        XCTAssertEqual(store.projectsByEnv["env-mac"]?.count, 0)
    }

    @MainActor
    func testOnlyFreshSelectedMachinesCanReportAllCaughtUp() async throws {
        let store = EnvironmentStore(isDemo: true)
        let date = try XCTUnwrap(store.complicationStatus?.updatedAt)
        XCTAssertTrue(store.inboxSync(at: date).isCurrent)
        store.healthByEnv["env-linux"] = .error("Offline")
        XCTAssertFalse(store.inboxSync(at: date).isCurrent)
        XCTAssertEqual(store.inboxSync(at: date).issues.first?.lastSync, date)
        store.selectedEnvironmentId = "env-mac"
        XCTAssertTrue(store.inboxSync(at: date).isCurrent)
        XCTAssertFalse(store.inboxSync(at: date.addingTimeInterval(30)).isCurrent)
        store.selectedEnvironmentId = "env-linux"
        store.healthByEnv["env-linux"] = .connecting
        XCTAssertFalse(store.inboxSync(at: date).isCurrent)
        store.applySnapshot(.init(schemaVersion: nil, snapshotSequence: 101, projects: [], threads: [],
                                  archivedThreads: nil), environmentId: "env-linux")
        XCTAssertTrue(store.allThreads.isEmpty)
        XCTAssertTrue(store.inboxSync(at: Date()).isCurrent)
        store.healthByEnv["env-linux"] = .error("Offline")
        XCTAssertFalse(store.inboxSync(at: Date()).isCurrent)
        store.selectedEnvironmentId = nil
        store.environments.append(PairedEnvironment(id: "new", label: "New", httpBaseURL: "", wsBaseURL: "",
                                                    accessToken: "", expiresAt: date, privateKeyRawBase64: "", pairedAt: date))
        XCTAssertNil(store.inboxSync(at: Date()).issues.first(where: { $0.id == "new" })?.lastSync)
        XCTAssertFalse(store.inboxSync(at: Date()).isCurrent)
    }
}
