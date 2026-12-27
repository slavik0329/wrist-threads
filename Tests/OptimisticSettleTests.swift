import XCTest
@testable import WristThreads

@MainActor
final class OptimisticSettleTests: XCTestCase {
    private func snapshot(_ sequence: Int, _ threads: [ThreadShell]) -> ShellSnapshotResponse {
        ShellSnapshotResponse(
            schemaVersion: nil, snapshotSequence: sequence, projects: [], threads: threads, archivedThreads: nil
        )
    }

    func testSettleMovesRowBeforeSendingAndSurvivesStaleRefresh() async throws {
        let store = EnvironmentStore(isDemo: true)
        let thread = try XCTUnwrap(store.readyThreads.first)
        let poll = snapshot(100, [thread.shell])
        store.applySnapshot(poll, environmentId: "env-linux")

        try await store.settle(thread) {
            XCTAssertEqual(store.readyThreads.map(\.environmentId), ["env-linux"])
            XCTAssertEqual(store.counts(for: thread.environmentId).ready, 0)
            XCTAssertEqual(store.settledThreads.map(\.id), [thread.id])
            XCTAssertTrue(try XCTUnwrap(store.thread(for: thread.id)).shell.isSettled)

            store.applySnapshot(poll, environmentId: thread.environmentId)
            store.selectedEnvironmentId = thread.environmentId
            XCTAssertTrue(store.readyThreads.isEmpty)
            try await store.settle(thread) { XCTFail("Sent duplicate Settle") }
        }

        store.applySnapshot(poll, environmentId: thread.environmentId)
        XCTAssertTrue(store.readyThreads.isEmpty)
        // A later server revision can reopen the thread even if we missed the settled snapshot.
        store.applySnapshot(snapshot(101, [thread.shell]), environmentId: thread.environmentId)
        XCTAssertEqual(store.readyThreads.map(\.id), [thread.id])
        XCTAssertTrue(store.settledThreads.isEmpty)
    }

    func testFailureRestoresOnlyTheAffectedRowAndAllowsRetry() async throws {
        let store = EnvironmentStore(isDemo: true)
        let thread = try XCTUnwrap(store.readyThreads.first)
        let running = try XCTUnwrap(store.runningThreads.first)
        do {
            try await store.settle(thread) {
                XCTAssertTrue(store.readyThreads.isEmpty)
                try await store.stop(running)
                XCTAssertEqual(store.readyThreads.map(\.id), [running.id])
                throw RPCError.notConnected
            }
            XCTFail("Expected relay failure")
        } catch RPCError.notConnected {}

        XCTAssertEqual(store.counts(for: thread.environmentId).ready, 2)
        XCTAssertTrue(store.settledThreads.isEmpty)
        XCTAssertTrue(store.runningThreads.isEmpty)
        try await store.settle(thread)
        XCTAssertEqual(store.settledThreads.map(\.id), [thread.id])
        try await store.unsettle(XCTUnwrap(store.settledThreads.first))
        XCTAssertEqual(store.readyThreads.count, 2)
    }

    func testLateFailureDoesNotOverwriteNewActivity() async throws {
        let store = EnvironmentStore(isDemo: true)
        let running = try XCTUnwrap(store.runningThreads.first)
        try await store.stop(running)
        let thread = try XCTUnwrap(store.thread(for: running.id))
        do {
            try await store.settle(thread) {
                store.applySnapshot(snapshot(100, [running.shell]), environmentId: thread.environmentId)
                XCTAssertEqual(store.runningThreads.map(\.id), [thread.id])
                throw RPCError.timeout
            }
            XCTFail("Expected timeout")
        } catch RPCError.timeout {}

        XCTAssertTrue(store.readyThreads.isEmpty)
        XCTAssertTrue(store.settledThreads.isEmpty)
        XCTAssertEqual(store.thread(for: thread.id)?.bucket, .running)
    }
}
