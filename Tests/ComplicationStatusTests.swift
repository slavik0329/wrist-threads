import XCTest
@testable import WristThreads

final class ComplicationStatusTests: XCTestCase {
    @MainActor
    func testCountsFollowInboxActionsAcrossAllMachines() async throws {
        let store = EnvironmentStore(isDemo: true)
        let initial = try XCTUnwrap(store.complicationStatus)
        XCTAssertEqual(initial.needsYou, 2)
        XCTAssertEqual(initial.working, 1)

        store.selectedEnvironmentId = "env-linux"
        XCTAssertEqual(store.needsYouThreads.count, 1)
        XCTAssertTrue(store.runningThreads.isEmpty)
        XCTAssertEqual(store.complicationStatus, initial)

        let thread = try XCTUnwrap(store.needsYouThreads.first)
        try await store.respondUserInput(thread, requestId: "req-migration", answers: ["q-1": "Dry run"])
        XCTAssertEqual(store.complicationStatus?.needsYou, 1)
        XCTAssertEqual(store.complicationStatus?.working, 2)
    }

    @MainActor
    func testPartialSyncDoesNotLookLikeAnEmptyInbox() async throws {
        let store = EnvironmentStore(isDemo: true)
        let oldest = try XCTUnwrap(store.complicationStatus?.updatedAt)
        let empty = ShellSnapshotResponse(
            schemaVersion: nil, snapshotSequence: 100, projects: [], threads: [], archivedThreads: nil
        )
        store.applySnapshot(empty, environmentId: "env-mac")
        XCTAssertEqual(store.complicationStatus, .init(needsYou: 1, working: 0, updatedAt: oldest))

        store.environments.append(PairedEnvironment(
            id: "new", label: "New", httpBaseURL: "", wsBaseURL: "",
            accessToken: "", expiresAt: Date(), privateKeyRawBase64: "", pairedAt: Date()
        ))
        XCTAssertNil(store.complicationStatus)
        store.applySnapshot(empty, environmentId: "new")
        store.applySnapshot(empty, environmentId: "env-linux")
        XCTAssertEqual(store.complicationStatus?.needsYou, 0)
        XCTAssertEqual(store.complicationStatus?.working, 0)
        store.environments = []
        XCTAssertNil(store.complicationStatus)
    }

    func testFreshnessAndReloads() {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func status(after seconds: TimeInterval, needsYou: Int = 1, working: Int = 2) -> ComplicationStatus {
            .init(needsYou: needsYou, working: working, updatedAt: time.addingTimeInterval(seconds))
        }

        let initial = status(after: 0)
        XCTAssertFalse(initial.isFresh(at: time.addingTimeInterval(-1)))
        XCTAssertTrue(initial.isFresh(at: time))
        XCTAssertTrue(initial.isFresh(at: time.addingTimeInterval(899)))
        XCTAssertFalse(initial.isFresh(at: time.addingTimeInterval(900)))
        XCTAssertTrue(initial.shouldReplace(nil))
        XCTAssertFalse(status(after: 6).shouldReplace(initial))
        XCTAssertTrue(status(after: 60).shouldReplace(initial))
        XCTAssertTrue(status(after: 6, needsYou: 0).shouldReplace(initial))
        XCTAssertTrue(status(after: 6, working: 3).shouldReplace(initial))
    }

    func testSharedRecordContainsOnlyCountsAndTime() throws {
        let status = ComplicationStatus(needsYou: 2, working: 1, updatedAt: Date())
        let data = try JSONEncoder().encode(status)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["needsYou", "working", "updatedAt"])
        XCTAssertEqual(try JSONDecoder().decode(ComplicationStatus.self, from: data), status)
    }
}
