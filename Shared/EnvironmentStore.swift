import Foundation
import Observation

enum ConnectionHealth: Equatable, Sendable {
    case idle
    case connecting
    case live
    case error(String)
}

struct InboxSync {
    struct Issue: Identifiable {
        let id: String
        let machine: String
        let reason: String
        let lastSync: Date?
        let connecting: Bool
    }
    let issues: [Issue]
    let lastSync: Date?
    var isCurrent: Bool { issues.isEmpty && lastSync != nil }
}

@MainActor
@Observable
final class EnvironmentStore {
    private static let snapshotCacheKey = "wristthreads_cached_snapshots_v2"
    private static let legacySnapshotCacheKey = "wristthreads_cached_snapshots_v1"
    private static let visitsKey = "wristthreads_project_visits"
    private static let maxCachedThreadsPerEnv = 80
    private static let maxCachedPreviewChars = 240

    var environments: [PairedEnvironment] = []
    var healthByEnv: [String: ConnectionHealth] = [:]
    var selectedEnvironmentId: String? = nil {
        didSet {
            if oldValue != selectedEnvironmentId {
                rebuildDerivedState()
            }
        }
    }
    var watchStatus = WatchSyncStatus()
    var watchSyncFeedback: String?

    // Precomputed, UI-ready buckets (rebuilt once per snapshot/batch update, never inside SwiftUI body).
    private(set) var needsYouThreads: [WatchThread] = []
    private(set) var runningThreads: [WatchThread] = []
    private(set) var readyThreads: [WatchThread] = []
    private(set) var snoozedThreads: [WatchThread] = []
    private(set) var settledThreads: [WatchThread] = []
    private(set) var countsByEnv: [String: EnvironmentThreadCounts] = [:]
    private(set) var projectsByEnv: [String: [ProjectShell]] = [:]
    private var watchVisits: [String: ProjectVisit] = [:]
    private var scratchIDs: [String: String] = [:]
    private(set) var modelsByEnv: [String: [AvailableModel]] = [:]
    private var threadsById: [String: WatchThread] = [:]

    let client = T3Client()
    @ObservationIgnored let imageCache = ThreadImageCache()
    @ObservationIgnored private let syncBridge = WatchSyncBridge.shared
    @ObservationIgnored private var snapshots: [String: CachedEnvironmentSnapshot] = [:]
    // Only change the displayed thread. Never write an unconfirmed Settle to the cache.
    private final class PendingSettle {
        let originalUpdatedAt: String
        let settledAt = T3DateParser.formatISO(Date())
        var acknowledgedAtSequence: Int?

        init(_ shell: ThreadShell) {
            originalUpdatedAt = shell.updatedAt
        }

        func applies(to shell: ThreadShell, sequence: Int, now: Date) -> Bool {
            // Full snapshots can expand a cached preview without changing the thread.
            if let acknowledgedAtSequence, sequence > acknowledgedAtSequence { return false }
            return shell.updatedAt == originalUpdatedAt && shell.inboxBucket(at: now) == .ready
        }
    }
    @ObservationIgnored private var pendingSettles: [String: PendingSettle] = [:]
    // The on-disk inbox is truncated. Only full responses can establish complication totals.
    private var refreshedAtByEnv: [String: Date] = [:]
    @ObservationIgnored private var sessions: [String: T3WebSocketSession] = [:]
    @ObservationIgnored private var connectingEnvIds: Set<String> = []
    @ObservationIgnored private var detailCache: [String: LoadedThreadDetail] = [:]
    @ObservationIgnored private var modelLoads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var demoQueue: [String: [QueuedReply]] = [:]
    @ObservationIgnored private var pendingEventsByEnv: [String: [ShellStreamEvent]] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var cacheSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pollTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollingEnabled = false
    @ObservationIgnored private var nextSnoozeExpiry = Date.distantFuture

    private let isDemo: Bool

    init(isDemo: Bool = DemoData.isEnabled) {
        self.isDemo = isDemo
        if isDemo {
            self.environments = DemoData.environments
            self.snapshots = DemoData.snapshots()
            self.refreshedAtByEnv = snapshots.mapValues(\.savedAt)
            for env in environments {
                healthByEnv[env.id] = .live
            }
            if ProcessInfo.processInfo.environment["WRISTTHREADS_SCREEN"] == "offline" {
                selectedEnvironmentId = "env-mac"
                snapshots.removeValue(forKey: "env-mac")
                refreshedAtByEnv.removeValue(forKey: "env-mac")
                healthByEnv["env-mac"] = .error("Machine unavailable")
            }
            self.watchStatus = WatchSyncStatus(
                isActivated: true,
                isPaired: true,
                isWatchAppInstalled: true,
                isReachable: true,
                detail: "Connected"
            )
            rebuildDerivedState()
            return
        }

        self.environments = KeychainStore.loadEnvironments()
        if let data = UserDefaults.standard.data(forKey: Self.visitsKey),
           let visits = try? JSONDecoder().decode([String: ProjectVisit].self, from: data) {
            watchVisits = visits
        }
        self.snapshots = Self.loadCachedSnapshots()
        rebuildDerivedState()

        syncBridge.provideCurrentEnvironments = { [weak self] in
            self?.environments ?? KeychainStore.loadEnvironments()
        }
        syncBridge.onReceiveEnvironments = { [weak self] incoming in
            Task { @MainActor in
                self?.applySyncedEnvironments(incoming)
            }
        }
        syncBridge.onStatusChange = { [weak self] newStatus in
            self?.watchStatus = newStatus
        }
        self.watchStatus = syncBridge.status
        syncBridge.activate()
    }

    // MARK: - Precomputed Accessors

    var allThreads: [WatchThread] {
        needsYouThreads + runningThreads + readyThreads + snoozedThreads + settledThreads
    }

    func thread(for id: String) -> WatchThread? {
        threadsById[id]
    }

    func counts(for environmentId: String) -> EnvironmentThreadCounts {
        countsByEnv[environmentId] ?? .zero
    }

    var complicationStatus: ComplicationStatus? {
        // A missing machine isn't an empty inbox. Age the total by the oldest response.
        let dates = environments.compactMap { refreshedAtByEnv[$0.id] }
        guard dates.count == environments.count, let oldest = dates.min() else { return nil }
        return ComplicationStatus(
            needsYou: countsByEnv.values.reduce(0) { $0 + $1.needsYou },
            working: countsByEnv.values.reduce(0) { $0 + $1.running },
            updatedAt: oldest
        )
    }

    var newThreadEnvironments: [PairedEnvironment] {
        environments.filter { selectedEnvironmentId == nil || $0.id == selectedEnvironmentId }
    }

    func inboxSync(at now: Date) -> InboxSync {
        let machines = newThreadEnvironments
        let issues = machines.compactMap { env -> InboxSync.Issue? in
            let health = healthByEnv[env.id] ?? .idle
            let fresh = refreshedAtByEnv[env.id]
            let saved = fresh ?? snapshots[env.id]?.savedAt
            let reason: String
            switch health {
            case .connecting: reason = "Syncing…"
            case .error(let message): reason = message.isEmpty ? "Connection failed" : message
            case .idle: reason = "Waiting for sync"
            case .live:
                // Five missed foreground polling intervals. Cached snapshots never prove freshness.
                if let fresh, (0..<30).contains(now.timeIntervalSince(fresh)) { return nil }
                reason = "Updates delayed"
            }
            return InboxSync.Issue(id: env.id, machine: env.label, reason: reason,
                                   lastSync: saved == .distantPast ? nil : saved, connecting: health == .connecting)
        }
        return InboxSync(issues: issues, lastSync: machines.compactMap { refreshedAtByEnv[$0.id] }.min())
    }

    func recordVisit(threadId: String) {
        guard let thread = thread(for: threadId) else { return }
        recordVisit(projectId: thread.shell.projectId, environmentId: thread.environmentId)
    }

    func recordVisit(projectId: String, environmentId: String, at date: Date = Date()) {
        guard projectsByEnv[environmentId]?.contains(where: { $0.id == projectId }) == true else { return }
        watchVisits[environmentId] = ProjectVisit(projectId: projectId, date: date)
        saveVisits()
    }

    private func saveVisits() {
        if !isDemo, let data = try? JSONEncoder().encode(watchVisits) {
            UserDefaults.standard.set(data, forKey: Self.visitsKey)
        }
    }

    var lastViewedProject: ProjectDestination? {
        var mostRecent: (destination: ProjectDestination, date: Date)?
        for env in newThreadEnvironments {
            let projects = projectsByEnv[env.id] ?? []
            func consider(_ id: String, at date: Date) {
                guard date > (mostRecent?.date ?? .distantPast),
                      let project = projects.first(where: { $0.id == id }) else { return }
                mostRecent = (ProjectDestination(env, project: project), date)
            }
            if let visit = watchVisits[env.id] { consider(visit.projectId, at: visit.date) }
            for shell in snapshots[env.id]?.threads ?? [] where !shell.isDeleted {
                if let date = shell.lastVisitedAt.flatMap(T3DateParser.parse) {
                    consider(shell.projectId, at: date)
                }
            }
        }
        return mostRecent?.destination
    }

    private func isScratch(_ project: ProjectShell, environmentId: String) -> Bool {
        if let id = scratchIDs[environmentId] { return id == project.id }
        // De-duplicate T3's built-in row before the first projects.ensureScratch response.
        // Never use the name or a path guess as a launch target.
        let path = project.workspaceRoot?.replacingOccurrences(of: "\\", with: "/") ?? ""
        return path.hasSuffix("/.t3/scratch") ||
            (path.hasSuffix("/scratch") && project.title.lowercased() == "no project")
    }

    func ensureScratchProject(environmentId: String) async throws -> String {
        guard environments.contains(where: { $0.id == environmentId }) else { throw RPCError.notConnected }
        let id: String
        if isDemo {
            id = "demo-scratch"
        } else {
            #if os(watchOS)
            id = try await syncBridge.relayEnsureScratch(environmentId: environmentId)
            #else
            id = try await T3CommandRelay.shared.ensureScratch(environmentId: environmentId)
            #endif
        }
        scratchIDs[environmentId] = id
        rebuildDerivedState()
        return id
    }

    func suggestedModel(for project: ProjectShell?, environmentId: String) -> ModelSelectionRecord? {
        let project = project ?? snapshots[environmentId]?.projects.first { isScratch($0, environmentId: environmentId) }
        if let selection = project?.defaultModelSelection, selection.resolvedInstanceId != nil {
            return selection
        }
        let recent = snapshots[environmentId]?.threads.filter {
            $0.isVisibleInInbox && $0.lineage?.isSubagent != true && $0.modelSelection?.resolvedInstanceId != nil
        } ?? []
        let inProject = recent.filter { $0.projectId == project?.id }
        return (inProject.isEmpty ? recent : inProject).max { $0.updatedDate < $1.updatedDate }?.modelSelection
    }

    func models(for environmentId: String) -> [AvailableModel] {
        if let fetched = modelsByEnv[environmentId], !fetched.isEmpty {
            return fetched
        }
        if isDemo {
            return DemoData.models
        }
        // Synthesize immediately from models observed on threads in this environment.
        guard let snap = snapshots[environmentId] else { return [] }
        var seen: Set<String> = []
        var list: [AvailableModel] = []
        for thread in snap.threads {
            guard let sel = thread.modelSelection else { continue }
            let inst = sel.resolvedInstanceId ?? thread.providerInstanceId ?? "default"
            let key = "\(inst)::\(sel.model)"
            guard seen.insert(key).inserted else { continue }
            list.append(
                AvailableModel(
                    instanceId: inst,
                    providerName: ModelSelectionRecord.providerLabel(for: sel.provider ?? inst),
                    driver: sel.provider ?? inst,
                    slug: sel.model,
                    displayName: sel.shortDisplayName
                )
            )
        }
        return list
    }

    func loadModels(for environmentId: String) async {
        guard environments.contains(where: { $0.id == environmentId }) else { return }
        if let pending = modelLoads[environmentId] {
            await pending.value
            return
        }
        if isDemo {
            modelsByEnv[environmentId] = DemoData.models
            return
        }
        let task = Task { [weak self] in
            #if os(watchOS)
            let fetched = try? await WatchSyncBridge.shared.relayFetchModelsFromPhone(environmentId: environmentId)
            #else
            let fetched = try? await T3CommandRelay.shared.fetchModels(environmentId: environmentId)
            #endif
            guard !Task.isCancelled, let self else { return }
            self.modelLoads.removeValue(forKey: environmentId)
            if let fetched, !fetched.isEmpty {
                self.modelsByEnv[environmentId] = fetched
            }
        }
        modelLoads[environmentId] = task
        await task.value
    }

    // MARK: - Pairing & Watch Sync

    func pair(target: ResolvedPairingTarget) async throws -> PairedEnvironment {
        let paired = try await client.pairEnvironment(target: target)
        upsertEnvironment(paired)
        syncToWatch()
        await refreshEnvironment(paired)
        return paired
    }

    private func clearEnvironmentState(id: String) {
        imageCache.remove(environmentId: id)
        pollTasks.removeValue(forKey: id)?.cancel()
        modelLoads.removeValue(forKey: id)?.cancel()
        modelsByEnv.removeValue(forKey: id)
        if let session = sessions.removeValue(forKey: id) {
            Task { await session.close() }
        }
        connectingEnvIds.remove(id)
        pendingEventsByEnv.removeValue(forKey: id)
        snapshots.removeValue(forKey: id)
        refreshedAtByEnv.removeValue(forKey: id)
        healthByEnv.removeValue(forKey: id)
        scratchIDs.removeValue(forKey: id)
        if watchVisits.removeValue(forKey: id) != nil { saveVisits() }
    }

    func removeEnvironment(id: String) {
        clearEnvironmentState(id: id)
        environments.removeAll { $0.id == id }
        if selectedEnvironmentId == id {
            selectedEnvironmentId = nil
        }
        rebuildDerivedState()
        KeychainStore.saveEnvironments(environments)
        scheduleSaveCachedSnapshots()
        syncToWatch()
    }

    func syncToWatch() {
        syncBridge.pushEnvironmentsToWatch(environments)
    }

    func requestSyncFromPhone(force: Bool = false) {
        watchSyncFeedback = nil
        if !force && !environments.isEmpty {
            // Already paired; only check iCloud Keychain quietly if something changed.
            let fromKeychain = KeychainStore.loadEnvironments()
            if !fromKeychain.isEmpty && fromKeychain != environments {
                applySyncedEnvironments(fromKeychain)
            }
            return
        }
        let fromKeychain = KeychainStore.loadEnvironments()
        if !fromKeychain.isEmpty && fromKeychain != environments {
            applySyncedEnvironments(fromKeychain)
            if !force { return }
        }
        syncBridge.requestSyncFromPhone(force: force) { [weak self] feedback in
            self?.watchSyncFeedback = feedback
        }
    }

    private func upsertEnvironment(_ env: PairedEnvironment) {
        if let idx = environments.firstIndex(where: { $0.id == env.id }) {
            environments[idx] = env
        } else {
            environments.append(env)
        }
        KeychainStore.saveEnvironments(environments)
    }

    private func applySyncedEnvironments(_ incoming: [PairedEnvironment]) {
        guard !isDemo else { return }
        guard incoming != environments else { return }

        let previousIds = Set(environments.map(\.id))
        let nextIds = Set(incoming.map(\.id))
        for removed in previousIds.subtracting(nextIds) {
            clearEnvironmentState(id: removed)
        }
        environments = incoming
        if let selectedEnvironmentId, !nextIds.contains(selectedEnvironmentId) {
            self.selectedEnvironmentId = nil
        }
        rebuildDerivedState()
        KeychainStore.saveEnvironments(incoming)
        scheduleSaveCachedSnapshots()
        Task {
            #if os(watchOS)
            // Credentials can arrive after the Watch app has gone to sleep.
            guard pollingEnabled else { return }
            #endif
            await connectAll(force: false)
        }
    }

    // MARK: - Refresh & Live Streaming

    func connectAll(force: Bool = false) async {
        guard !isDemo else { return }
        #if os(watchOS)
        // Keep retrying even if no machine was reachable at launch.
        pollingEnabled = true
        startFallbackPollingIfNeeded()
        #endif
        let targets = environments.filter { env in
            if connectingEnvIds.contains(env.id) { return false }
            if !force, sessions[env.id] != nil, healthByEnv[env.id] == .live {
                return false
            }
            return true
        }
        guard !targets.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for env in targets {
                group.addTask {
                    await self.refreshAndStream(env)
                }
            }
        }
    }

    func disconnectAll() {
        flushTask?.cancel()
        flushTask = nil
        pollingEnabled = false
        for task in pollTasks.values { task.cancel() }
        pollTasks.removeAll()
        pendingEventsByEnv.removeAll()
        connectingEnvIds.removeAll()

        let active = sessions
        sessions.removeAll()
        for (_, session) in active {
            Task { await session.close() }
        }
        for key in healthByEnv.keys {
            if healthByEnv[key] == .live || healthByEnv[key] == .connecting {
                healthByEnv[key] = .idle
            }
        }
    }

    func refreshAllHTTP() async {
        guard !isDemo else { return }
        await withTaskGroup(of: Void.self) { group in
            for env in environments {
                group.addTask {
                    await self.refreshEnvironment(env)
                }
            }
        }
    }

    func refreshEnvironment(_ initialEnv: PairedEnvironment) async {
        if isDemo {
            guard ProcessInfo.processInfo.environment["WRISTTHREADS_SCREEN"] == "offline" else { return }
            applySnapshot(.init(schemaVersion: nil, snapshotSequence: 1, projects: [], threads: [],
                                archivedThreads: nil), environmentId: initialEnv.id)
            return
        }
        healthByEnv[initialEnv.id] = .connecting
        var env = initialEnv
        do {
            if env.needsRenewal {
                env = try await client.renewAccessToken(for: env)
                upsertEnvironment(env)
            }
            let snap = try await client.fetchShellSnapshot(for: env)
            applySnapshot(snap, environmentId: env.id)
        } catch {
            healthByEnv[env.id] = .error(error.localizedDescription)
        }
    }

    private func refreshAndStream(_ initialEnv: PairedEnvironment) async {
        let envId = initialEnv.id
        guard !connectingEnvIds.contains(envId) else { return }
        connectingEnvIds.insert(envId)
        defer { connectingEnvIds.remove(envId) }

        var env = initialEnv
        healthByEnv[envId] = .connecting

        do {
            if env.needsRenewal {
                env = try await client.renewAccessToken(for: env)
                upsertEnvironment(env)
            }
            let snap = try await client.fetchShellSnapshot(for: env)
            applySnapshot(snap, environmentId: envId)

            #if !os(watchOS)
            try await openWebSocket(for: env, afterSequence: snap.snapshotSequence)
            #endif
        } catch {
            healthByEnv[envId] = .error(error.localizedDescription)
        }
    }

    private func startFallbackPollingIfNeeded() {
        #if os(watchOS)
        // Each machine waits six seconds from its own last response.
        for env in environments where pollTasks[env.id] == nil {
            let id = env.id
            pollTasks[id] = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    if self.connectingEnvIds.contains(id) { continue }
                    await self.refreshEnvironmentById(id)
                }
            }
        }
        #endif
    }

    private func refreshEnvironmentById(_ environmentId: String) async {
        guard let env = environments.first(where: { $0.id == environmentId }) else { return }
        do {
            let snap = try await client.fetchShellSnapshot(for: env)
            guard !Task.isCancelled else { return }
            applySnapshot(snap, environmentId: env.id)
        } catch {
            guard !Task.isCancelled, environments.contains(where: { $0.id == environmentId }) else { return }
            healthByEnv[env.id] = .error(error.localizedDescription)
        }
    }

    private func openWebSocket(for env: PairedEnvironment, afterSequence: Int?) async throws {
        if let existing = sessions.removeValue(forKey: env.id) {
            await existing.close()
        }
        let envId = env.id
        let ws = T3WebSocketSession(
            environment: env,
            client: client,
            onShellEvents: { [weak self] events in
                self?.enqueueShellEvents(events, environmentId: envId)
            },
            onDisconnect: { [weak self] error in
                guard let self else { return }
                self.sessions.removeValue(forKey: envId)
                #if os(watchOS)
                if self.pollingEnabled, error != nil {
                    self.startFallbackPollingIfNeeded()
                }
                #else
                if let error {
                    self.healthByEnv[envId] = .error(error.localizedDescription)
                } else {
                    self.healthByEnv[envId] = .idle
                }
                #endif
            }
        )
        sessions[envId] = ws
        do {
            try await ws.connect(subscribeToShell: true, afterSequence: afterSequence)
        } catch {
            sessions.removeValue(forKey: envId)
            await ws.close()
            throw error
        }
    }

    private func dispatchCommand(
        environmentId: String, command: [String: Any], onAccepted: () -> Void = {}
    ) async throws {
        #if os(watchOS)
        // Watch does all reads directly over HTTPS; write commands relay through iPhone's WebSocket
        // because watchOS blocks direct WebSockets (Apple TN3135).
        let commandJson = try T3Commands.encodeToJSONString(command)
        try await syncBridge.relayCommandToPhone(environmentId: environmentId, commandJson: commandJson)
        // Confirm the write now. Keep conflicting actions locked while the
        // subsequent read reconciles state, even if that read ultimately fails.
        onAccepted()
        await refreshEnvironmentById(environmentId)
        #else
        if let existing = sessions[environmentId] {
            do {
                try await existing.dispatchCommand(command)
                onAccepted()
                flushPendingEventsNow()
                return
            } catch {
                sessions.removeValue(forKey: environmentId)
                await existing.close()
            }
        }

        if let env = environments.first(where: { $0.id == environmentId }) {
            let seq = snapshots[environmentId]?.snapshotSequence
            try await openWebSocket(for: env, afterSequence: seq)
            if let session = sessions[environmentId] {
                try await session.dispatchCommand(command)
                onAccepted()
                flushPendingEventsNow()
                return
            }
        }

        throw RPCError.notConnected
        #endif
    }

    // MARK: - Detail Loading & Commands

    func loadThreadDetail(for thread: WatchThread) async throws -> LoadedThreadDetail {
        if isDemo {
            if thread.threadId == "t-sync" || thread.threadId == "t-migration", thread.shell.status == "completed" {
                return LoadedThreadDetail(latestMessages: [
                    ConversationMessageRecord(id: "final", role: "assistant", text: "Final checks passed.",
                                              createdAt: nil, updatedAt: nil)
                ], pendingRequest: nil)
            }
            let detail = DemoData.detail(for: thread.threadId)
            return LoadedThreadDetail(
                latestMessages: detail.latestMessages, historyCursor: detail.historyCursor,
                toolImages: detail.toolImages, queuedReplies: demoQueue[thread.id] ?? [],
                pendingRequest: thread.shell.needsAttention ? detail.pendingRequest : nil, activeWork: detail.activeWork
            )
        }
        guard let env = environments.first(where: { $0.id == thread.environmentId }) else {
            throw RPCError.notConnected
        }
        let detail = try await client.fetchThreadDetail(for: env, threadId: thread.threadId)
        try Task.checkCancellation()
        // Keep only a small preview between visits. Decisions and the history
        // cursor must come from the fresh snapshot when the thread reopens.
        detailCache[thread.id] = LoadedThreadDetail(
            latestMessages: Array(detail.latestMessages.suffix(ThreadHistory.batchSize)),
            pendingRequest: nil, activeWork: detail.activeWork
        )
        return detail
    }

    func loadThreadHistory(for thread: WatchThread, cursor: String) async throws -> ThreadHistoryPage {
        if isDemo {
            try await Task.sleep(for: .milliseconds(300))
            return DemoData.history(cursor: cursor)
        }
        guard let env = environments.first(where: { $0.id == thread.environmentId }) else {
            throw RPCError.notConnected
        }
        return try await client.fetchThreadHistory(for: env, threadId: thread.threadId, cursor: cursor)
    }

    func cachedDetail(for threadId: String) -> LoadedThreadDetail? {
        detailCache[threadId]
    }

    func finishDemoRun(_ thread: WatchThread) {
        guard isDemo else { return }
        mutateDemoThread(thread) { $0.clearingPendingRequest(newStatus: "completed") }
    }

    func settle(_ thread: WatchThread) async throws {
        try await settle(thread) {
            if isDemo {
                mutateDemoThread(thread) { $0.settled(at: T3DateParser.formatISO(Date())) }
                return
            }
            try await dispatchCommand(
                environmentId: thread.environmentId,
                command: T3Commands.settle(threadId: thread.threadId)
            )
        }
    }

    func settle(_ thread: WatchThread, send: () async throws -> Void) async throws {
        guard pendingSettles[thread.id] == nil else { return }
        guard let current = threadsById[thread.id], current.bucket == .ready else {
            return try await send()
        }
        let pending = PendingSettle(current.shell)
        pendingSettles[thread.id] = pending
        rebuildDerivedState()
        do {
            try await send()
            // A successful relay can be followed by a failed or stale refresh.
            // Keep the projection until the server advances beyond that snapshot.
            pending.acknowledgedAtSequence = snapshots[thread.environmentId]?.snapshotSequence
        } catch {
            if pendingSettles[thread.id] === pending {
                pendingSettles.removeValue(forKey: thread.id)
                rebuildDerivedState()
            }
            throw error
        }
    }

    func unsettle(_ thread: WatchThread) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.with(settledOverride: "active", settledAt: nil, snoozedUntil: nil)
            }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.unsettle(threadId: thread.threadId)
        )
    }

    func snooze(_ thread: WatchThread, until: Date) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.with(settledOverride: nil, settledAt: nil, snoozedUntil: T3DateParser.formatISO(until))
            }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.snooze(threadId: thread.threadId, until: until)
        )
    }

    func unsnooze(_ thread: WatchThread) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.with(settledOverride: old.settledOverride, settledAt: old.settledAt, snoozedUntil: nil)
            }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.unsnooze(threadId: thread.threadId)
        )
    }

    func respondApproval(
        _ thread: WatchThread, requestId: String, decision: String, onAccepted: () -> Void = {}
    ) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.clearingPendingRequest(newStatus: decision == "decline" ? "interrupted" : "running")
            }
            onAccepted()
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.respondApproval(threadId: thread.threadId, requestId: requestId, decision: decision),
            onAccepted: onAccepted
        )
    }

    func respondUserInput(
        _ thread: WatchThread, requestId: String, answers: [String: Any], onAccepted: () -> Void = {}
    ) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.clearingPendingRequest(newStatus: "running")
            }
            onAccepted()
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.respondUserInput(threadId: thread.threadId, requestId: requestId, answers: answers),
            onAccepted: onAccepted
        )
    }

    func dismissUserInput(_ thread: WatchThread, requestId: String) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.clearingPendingRequest(newStatus: "completed")
            }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.dismissUserInput(threadId: thread.threadId, requestId: requestId)
        )
    }

    func startThread(_ launch: ThreadLaunch) async throws -> String {
        let envId = launch.environmentId
        let scratch = scratchIDs[envId] == launch.projectId && launch.workspace == .current
        guard environments.contains(where: { $0.id == envId }),
              scratch || projectsByEnv[envId]?.contains(where: { $0.id == launch.projectId }) == true else {
            throw RPCError.serverFailure("Project unavailable. Choose another project.")
        }
        let watchId = "\(envId)::\(launch.threadId)"
        // A poll can confirm a launch before the relay replies or after a timeout.
        if let existing = thread(for: watchId) { return existing.id }

        let receipt: ThreadLaunchReceipt
        if isDemo {
            receipt = ThreadLaunchReceipt(threadId: launch.threadId, sequence: nil)
        } else {
            #if os(watchOS)
            receipt = try await syncBridge.relayLaunchToPhone(launch)
            #else
            receipt = try await T3CommandRelay.shared.launchThread(
                environmentId: envId, commandJson: T3Commands.encodeToJSONString(launch.payload)
            )
            #endif
        }

        guard environments.contains(where: { $0.id == envId }) else { throw RPCError.notConnected }
        let current = snapshots[envId]
        if thread(for: watchId) == nil {
            var projects = current?.projects ?? []
            if scratch && !projects.contains(where: { $0.id == launch.projectId }) {
                projects.append(ProjectShell(id: launch.projectId, title: "No Project", workspaceRoot: nil, archivedAt: nil))
            }
            snapshots[envId] = CachedEnvironmentSnapshot(
                environmentId: envId,
                snapshotSequence: max(current?.snapshotSequence ?? 0, receipt.sequence ?? 0),
                projects: projects,
                threads: (current?.threads ?? []) + [launch.initialShell()],
                savedAt: current?.savedAt ?? .distantPast
            )
            rebuildDerivedState()
            scheduleSaveCachedSnapshots()
        }
        if !isDemo {
            Task { await refreshEnvironmentById(envId) }
        }
        return watchId
    }

    func sendMessage(
        _ thread: WatchThread,
        text: String,
        delivery: ReplyDelivery,
        modelSelection: ModelSelectionRecord? = nil,
        onAccepted: () -> Void = {}
    ) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let current = self.thread(for: thread.id) else { throw RPCError.notConnected }
        switch delivery {
        case .steer(let runId) where current.shell.steerableRunId != runId:
            throw RPCError.serverFailure("That run changed. Review your reply and send again.")
        case .queue where current.shell.activeRunId != thread.shell.activeRunId || !current.shell.needsDeliveryChoice:
            throw RPCError.serverFailure("That run changed. Review your reply and send again.")
        case .start where current.shell.needsDeliveryChoice:
            throw RPCError.serverFailure("A run started. Choose how to send your reply.")
        default: break
        }
        if isDemo {
            if ProcessInfo.processInfo.environment["WRISTTHREADS_REPLY_FAILURE"] == "1" {
                throw RPCError.serverFailure("Phone unavailable")
            }
            if delivery == .queue {
                demoQueue[thread.id, default: []].append(QueuedReply(id: UUID().uuidString, text: trimmed))
            } else {
                mutateDemoThread(current) { $0.clearingPendingRequest(newStatus: "running") }
            }
            onAccepted()
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.sendMessage(
                threadId: thread.threadId,
                text: trimmed,
                delivery: delivery,
                modelSelection: modelSelection
            ),
            onAccepted: onAccepted
        )
    }

    func cancelQueuedReply(_ reply: QueuedReply, in thread: WatchThread) async throws {
        if isDemo {
            demoQueue[thread.id]?.removeAll { $0.id == reply.id }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.cancelQueuedReply(threadId: thread.threadId, runId: reply.id)
        )
    }

    func stop(_ thread: WatchThread) async throws {
        if isDemo {
            mutateDemoThread(thread) { old in
                old.clearingPendingRequest(newStatus: "interrupted")
            }
            return
        }
        try await dispatchCommand(
            environmentId: thread.environmentId,
            command: T3Commands.stopThread(threadId: thread.threadId, activeRunId: thread.shell.activeRunId)
        )
    }

    // MARK: - Snapshot Mutation, Coalescing & Derived Indexing

    func applySnapshot(_ snap: ShellSnapshotResponse, environmentId: String, at now: Date = Date()) {
        guard environments.contains(where: { $0.id == environmentId }) else { return }
        // A poll started before a successful launch must not erase the new thread.
        let previous = snapshots[environmentId]
        guard snap.snapshotSequence >= (previous?.snapshotSequence ?? 0) else { return }
        pendingEventsByEnv.removeValue(forKey: environmentId)
        let hadFullSnapshot = refreshedAtByEnv.updateValue(now, forKey: environmentId) != nil
        healthByEnv[environmentId] = .live
        // The disk cache can be truncated at the very same sequence. A newer
        // sequence can also resolve an optimistic settle with unchanged rows.
        if hadFullSnapshot, let previous, previous.snapshotSequence == snap.snapshotSequence,
           previous.projects == snap.projects, previous.threads == snap.threads {
            if now >= nextSnoozeExpiry { rebuildDerivedState(now: now) }
            return
        }
        snapshots[environmentId] = CachedEnvironmentSnapshot(
            environmentId: environmentId,
            snapshotSequence: snap.snapshotSequence,
            projects: snap.projects,
            threads: snap.threads,
            savedAt: now
        )
        rebuildDerivedState(now: now)
        scheduleSaveCachedSnapshots()
    }

    private func enqueueShellEvents(_ events: [ShellStreamEvent], environmentId: String) {
        guard !events.isEmpty else { return }

        // If a full snapshot arrived, drop earlier buffered deltas and apply immediately.
        if let lastSnapshotIndex = events.lastIndex(where: {
            if case .snapshot = $0 { return true }
            return false
        }) {
            pendingEventsByEnv.removeValue(forKey: environmentId)
            for event in events[lastSnapshotIndex...] {
                mutateSnapshotInMemory(event, environmentId: environmentId)
            }
            rebuildDerivedState()
            scheduleSaveCachedSnapshots()
            return
        }

        pendingEventsByEnv[environmentId, default: []].append(contentsOf: events)
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                self?.flushPendingEventsNow()
            }
        }
    }

    private func flushPendingEventsNow() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingEventsByEnv.isEmpty else { return }

        let queued = pendingEventsByEnv
        pendingEventsByEnv.removeAll(keepingCapacity: true)

        var mutated = false
        for (envId, events) in queued {
            for event in events {
                if mutateSnapshotInMemory(event, environmentId: envId) {
                    mutated = true
                }
            }
        }

        if mutated {
            rebuildDerivedState()
            scheduleSaveCachedSnapshots()
        }
    }

    @discardableResult
    private func mutateSnapshotInMemory(_ event: ShellStreamEvent, environmentId: String) -> Bool {
        switch event {
        case .snapshot(let snap):
            snapshots[environmentId] = CachedEnvironmentSnapshot(
                environmentId: environmentId,
                snapshotSequence: snap.snapshotSequence,
                projects: snap.projects,
                threads: snap.threads,
                savedAt: Date()
            )
            return true

        case .projectUpdated(let project):
            guard let current = snapshots[environmentId] else { return false }
            var projects = current.projects
            if let idx = projects.firstIndex(where: { $0.id == project.id }) {
                if projects[idx] == project { return false }
                projects[idx] = project
            } else {
                projects.append(project)
            }
            snapshots[environmentId] = CachedEnvironmentSnapshot(
                environmentId: environmentId,
                snapshotSequence: current.snapshotSequence,
                projects: projects,
                threads: current.threads,
                savedAt: Date()
            )
            return true

        case .projectRemoved(let projectId):
            guard let current = snapshots[environmentId] else { return false }
            let projects = current.projects.filter { $0.id != projectId }
            guard projects.count != current.projects.count else { return false }
            snapshots[environmentId] = CachedEnvironmentSnapshot(
                environmentId: environmentId,
                snapshotSequence: current.snapshotSequence,
                projects: projects,
                threads: current.threads,
                savedAt: Date()
            )
            return true

        case .threadUpdated(let thread, let location):
            guard let current = snapshots[environmentId] else { return false }
            var threads = current.threads
            if location == "archive" {
                let before = threads.count
                threads.removeAll { $0.id == thread.id }
                guard threads.count != before else { return false }
            } else if let idx = threads.firstIndex(where: { $0.id == thread.id }) {
                if threads[idx] == thread { return false }
                threads[idx] = thread
            } else {
                threads.append(thread)
            }
            snapshots[environmentId] = CachedEnvironmentSnapshot(
                environmentId: environmentId,
                snapshotSequence: current.snapshotSequence,
                projects: current.projects,
                threads: threads,
                savedAt: Date()
            )
            return true

        case .threadRemoved(let threadId):
            guard let current = snapshots[environmentId] else { return false }
            let threads = current.threads.filter { $0.id != threadId }
            guard threads.count != current.threads.count else { return false }
            snapshots[environmentId] = CachedEnvironmentSnapshot(
                environmentId: environmentId,
                snapshotSequence: current.snapshotSequence,
                projects: current.projects,
                threads: threads,
                savedAt: Date()
            )
            return true
        }
    }

    /// Single-pass indexing of all visible threads into pre-sorted buckets + O(1) lookup dictionary.
    private func rebuildDerivedState(now: Date = Date()) {
        nextSnoozeExpiry = .distantFuture
        var nextNeedsYou: [WatchThread] = []
        var nextRunning: [WatchThread] = []
        var nextReady: [WatchThread] = []
        var nextSnoozed: [WatchThread] = []
        var nextSettled: [WatchThread] = []
        var nextById: [String: WatchThread] = [:]
        var nextPendingSettles: [String: PendingSettle] = [:]
        var nextCounts: [String: EnvironmentThreadCounts] = [:]
        var nextProjects: [String: [ProjectShell]] = [:]

        for env in environments {
            guard let snap = snapshots[env.id] else {
                nextCounts[env.id] = .zero
                continue
            }

            var projectMap: [String: ProjectShell] = [:]
            projectMap.reserveCapacity(snap.projects.count)
            for proj in snap.projects {
                projectMap[proj.id] = proj
            }

            nextProjects[env.id] = snap.projects.filter { $0.archivedAt == nil && !isScratch($0, environmentId: env.id) }.sorted { lhs, rhs in
                if (lhs.pinnedAt != nil) != (rhs.pinnedAt != nil) { return lhs.pinnedAt != nil }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }

            let includedInFilter = (selectedEnvironmentId == nil || selectedEnvironmentId == env.id)
            var envNeedsYou = 0
            var envRunning = 0
            var envReady = 0

            for thread in snap.threads where thread.isVisibleInInbox {
                let project = projectMap[thread.projectId]
                var shell = thread
                if !pendingSettles.isEmpty {
                    let id = WatchThread.id(environmentId: env.id, threadId: thread.id)
                    if let pending = pendingSettles[id],
                       pending.applies(to: thread, sequence: snap.snapshotSequence, now: now) {
                        shell = thread.settled(at: pending.settledAt)
                        nextPendingSettles[id] = pending
                    }
                }
                let watchThread = WatchThread(
                    environmentId: env.id,
                    environmentLabel: env.label,
                    projectTitle: project?.title ?? env.label,
                    projectIcon: project?.projectIcon,
                    shell: shell,
                    now: now
                )
                if let until = watchThread.snoozedUntilDate, until > now {
                    nextSnoozeExpiry = min(nextSnoozeExpiry, until)
                }

                switch watchThread.bucket {
                case .needsYou:
                    envNeedsYou += 1
                    if includedInFilter { nextNeedsYou.append(watchThread) }
                case .running:
                    envRunning += 1
                    if includedInFilter { nextRunning.append(watchThread) }
                case .ready:
                    envReady += 1
                    if includedInFilter { nextReady.append(watchThread) }
                case .snoozed:
                    if includedInFilter { nextSnoozed.append(watchThread) }
                case .settled:
                    if includedInFilter { nextSettled.append(watchThread) }
                }

                nextById[watchThread.id] = watchThread
            }

            nextCounts[env.id] = EnvironmentThreadCounts(
                needsYou: envNeedsYou,
                running: envRunning,
                ready: envReady
            )
        }

        pendingSettles = nextPendingSettles
        nextNeedsYou.sort { $0.updatedDate > $1.updatedDate }
        nextRunning.sort { $0.updatedDate > $1.updatedDate }
        nextReady.sort { $0.updatedDate > $1.updatedDate }
        nextSnoozed.sort { $0.updatedDate > $1.updatedDate }
        nextSettled.sort { $0.updatedDate > $1.updatedDate }

        if needsYouThreads != nextNeedsYou { needsYouThreads = nextNeedsYou }
        if runningThreads != nextRunning { runningThreads = nextRunning }
        if readyThreads != nextReady { readyThreads = nextReady }
        if snoozedThreads != nextSnoozed { snoozedThreads = nextSnoozed }
        if settledThreads != nextSettled { settledThreads = nextSettled }
        if projectsByEnv != nextProjects { projectsByEnv = nextProjects }
        if countsByEnv != nextCounts { countsByEnv = nextCounts }
        if threadsById != nextById { threadsById = nextById }
    }

    private func mutateDemoThread(_ target: WatchThread, transform: (ThreadShell) -> ThreadShell) {
        guard let current = snapshots[target.environmentId] else { return }
        let updated = current.threads.map { $0.id == target.threadId ? transform($0) : $0 }
        snapshots[target.environmentId] = CachedEnvironmentSnapshot(
            environmentId: current.environmentId,
            snapshotSequence: current.snapshotSequence + 1,
            projects: current.projects,
            threads: updated,
            savedAt: Date()
        )
        rebuildDerivedState()
    }

    // MARK: - Off-Main-Actor Snapshot Cache

    private static func loadCachedSnapshots() -> [String: CachedEnvironmentSnapshot] {
        if UserDefaults.standard.object(forKey: legacySnapshotCacheKey) != nil {
            UserDefaults.standard.removeObject(forKey: legacySnapshotCacheKey)
        }
        guard let data = UserDefaults.standard.data(forKey: snapshotCacheKey),
              let decoded = try? JSONDecoder().decode([String: CachedEnvironmentSnapshot].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func scheduleSaveCachedSnapshots() {
        guard !isDemo else { return }
        cacheSaveTask?.cancel()
        let copy = snapshots
        let cacheKey = Self.snapshotCacheKey
        let maxThreads = Self.maxCachedThreadsPerEnv
        let maxPreview = Self.maxCachedPreviewChars

        cacheSaveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }

            var compacted: [String: CachedEnvironmentSnapshot] = [:]
            compacted.reserveCapacity(copy.count)
            for (envId, snap) in copy {
                let visible = snap.threads.filter(\.isVisibleInInbox)
                let sorted = visible
                    .map { ($0, T3DateParser.parse($0.updatedAt) ?? .distantPast) }
                    .sorted { $0.1 > $1.1 }
                    .prefix(maxThreads)
                    .map { $0.0.truncatedForCache(maxPreviewChars: maxPreview) }

                compacted[envId] = CachedEnvironmentSnapshot(
                    environmentId: snap.environmentId,
                    snapshotSequence: snap.snapshotSequence,
                    projects: snap.projects,
                    threads: Array(sorted),
                    savedAt: snap.savedAt
                )
            }

            guard !Task.isCancelled,
                  let data = try? JSONEncoder().encode(compacted) else { return }
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}

private extension ThreadShell {
    func truncatedForCache(maxPreviewChars: Int) -> ThreadShell {
        guard let msg = latestVisibleMessage, msg.text.count > maxPreviewChars else {
            return self
        }
        let clipped = LatestMessageSummary(
            id: msg.id,
            role: msg.role,
            text: String(msg.text.prefix(maxPreviewChars)) + "…",
            updatedAt: msg.updatedAt
        )
        return ThreadShell(
            id: id,
            projectId: projectId,
            title: title,
            status: status,
            providerInstanceId: providerInstanceId,
            modelSelection: modelSelection,
            branch: branch,
            activeRunId: activeRunId,
            activityRunStatus: activityRunStatus,
            activityRunStartedAt: activityRunStartedAt,
            latestRunStartedAt: latestRunStartedAt,
            pendingRuntimeRequest: pendingRuntimeRequest,
            latestVisibleMessage: clipped,
            lastVisitedAt: lastVisitedAt,
            lastError: lastError,
            updatedAt: updatedAt,
            createdAt: createdAt,
            archivedAt: archivedAt,
            settledOverride: settledOverride,
            settledAt: settledAt,
            snoozedUntil: snoozedUntil,
            pinnedAt: pinnedAt,
            deletedAt: deletedAt,
            lineage: lineage,
            hasActionableProposedPlan: hasActionableProposedPlan
        )
    }

    func settled(at time: String) -> ThreadShell {
        with(settledOverride: "settled", settledAt: time, snoozedUntil: nil, updatedAt: time)
    }

    func with(
        settledOverride: String?, settledAt: String?, snoozedUntil: String?,
        updatedAt: String = T3DateParser.formatISO(Date())
    ) -> ThreadShell {
        ThreadShell(
            id: id,
            projectId: projectId,
            title: title,
            status: status,
            providerInstanceId: providerInstanceId,
            modelSelection: modelSelection,
            branch: branch,
            activeRunId: activeRunId,
            activityRunStatus: activityRunStatus,
            activityRunStartedAt: activityRunStartedAt,
            latestRunStartedAt: latestRunStartedAt,
            pendingRuntimeRequest: pendingRuntimeRequest,
            latestVisibleMessage: latestVisibleMessage,
            lastVisitedAt: lastVisitedAt,
            lastError: lastError,
            updatedAt: updatedAt,
            createdAt: createdAt,
            archivedAt: archivedAt,
            settledOverride: settledOverride,
            settledAt: settledAt,
            snoozedUntil: snoozedUntil,
            pinnedAt: pinnedAt,
            deletedAt: deletedAt,
            lineage: lineage,
            hasActionableProposedPlan: hasActionableProposedPlan
        )
    }

    func clearingPendingRequest(newStatus: String) -> ThreadShell {
        ThreadShell(
            id: id,
            projectId: projectId,
            title: title,
            status: newStatus,
            providerInstanceId: providerInstanceId,
            modelSelection: modelSelection,
            branch: branch,
            activeRunId: newStatus == "running" ? activeRunId : nil,
            activityRunStatus: newStatus == "running" ? "running" : nil,
            activityRunStartedAt: newStatus == "running" ? T3DateParser.formatISO(Date()) : nil,
            latestRunStartedAt: latestRunStartedAt,
            pendingRuntimeRequest: nil,
            latestVisibleMessage: latestVisibleMessage,
            lastVisitedAt: lastVisitedAt,
            lastError: lastError,
            updatedAt: T3DateParser.formatISO(Date()),
            createdAt: createdAt,
            archivedAt: archivedAt,
            settledOverride: settledOverride,
            settledAt: settledAt,
            snoozedUntil: snoozedUntil,
            pinnedAt: pinnedAt,
            deletedAt: deletedAt,
            lineage: lineage,
            hasActionableProposedPlan: hasActionableProposedPlan
        )
    }
}
