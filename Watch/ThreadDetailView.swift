import SwiftUI
import WatchKit

struct ThreadDetailView: View {
    @Bindable var store: EnvironmentStore
    let threadId: String

    @State private var detail: LoadedThreadDetail?
    @State private var isLoading = false
    @State private var isBusy = false
    @State private var gallery: ImageGallery?
    @State private var showSnooze = false
    @State private var showModelPicker = false
    @State private var showActionsSheet = false
    @State private var expandedMessageIds: Set<String> = []
    @State private var reply = ReplyDraft()
    @State private var deliveryChoice: WatchThread?
    @State private var queuedToCancel: QueuedReply?
    @State private var deliveryNotice: String?
    @State private var loadGeneration = 0
    @State private var selectedModel: ModelSelectionRecord?
    @State private var loadError: String?
    @State private var errorMessage: String?
    @State private var didInitialScroll = false
    @State private var position = ScrollPosition()
    @State private var scrollMode = ScrollMode.automatic
    @State private var history = ThreadHistory()
    @State private var loadingHistory = false
    @State private var historyFailed = false
    @State private var preserveAfterPrepend = false

    private var thread: WatchThread? {
        store.thread(for: threadId)
    }

    private enum ScrollMode: Equatable {
        case automatic
        case reading
        case following(submittedRequest: String?)
    }

    // A send can be accepted before the refreshed shell and messages arrive.
    // Observe the content that actually changed, ignoring timer ticks and polls.
    private struct ThreadUpdate: Equatable {
        let messageID: String?
        let isAssistant: Bool
        let running: Bool
        let work: ActiveWorkSummary?
        let requestID: String?

        func target(after previous: Self?, submitted: String?) -> String? {
            if let requestID, requestID != submitted {
                return "pending-card"
            }
            // A reply can arrive while the run is still marked as working.
            if let previous, previous.messageID != messageID, isAssistant {
                return messageID
            }
            return running ? "work-card" : messageID
        }
    }

    private var updateAfterSend: ThreadUpdate? {
        guard case .following = scrollMode, reply.text.isEmpty, let thread else { return nil }
        let latest = history.visible.last
        return ThreadUpdate(
            messageID: latest?.id ?? thread.shell.latestVisibleMessage?.id,
            isAssistant: (latest?.role ?? thread.shell.latestVisibleMessage?.role) == "assistant",
            running: thread.shell.isRunning,
            work: detail?.activeWork,
            requestID: thread.shell.pendingRuntimeRequest?.id ?? detail?.pendingRequest?.requestId
        )
    }

    private var completedReply: ConversationMessageRecord? {
        guard thread?.shell.status == "completed", let last = detail?.latestMessages.last,
              last.role == "assistant" else { return nil }
        return last
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let thread {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 10) {
                            header(thread)
                                .id("thread-top")
                            messageSection(thread)
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { old, new in
                            // Keep the current row still when prepending history, or when
                            // messages change entirely above the question or composer.
                            guard old.height != new.height, preserveAfterPrepend || old.maxY < 0 else { return }
                            preserveAfterPrepend = false
                            position.scrollTo(y: max(0, new.height - old.maxY))
                        }

                        if detail?.pendingRequest != nil || detail?.hasUnresolvedRequest == true || thread.shell.needsAttention {
                            PendingRequestView(
                                store: store, thread: thread, request: detail?.pendingRequest,
                                isBusy: $isBusy, refresh: reloadDetail,
                                scrollToQuestion: { proxy.scrollTo("pending-card", anchor: .top) },
                                onSubmitted: { followAfterSend(requestID: $0) }
                            )
                            .id(detail?.pendingRequest?.requestId)
                            .disabled(isLoading && detail?.pendingRequest?.requestId != thread.shell.pendingRuntimeRequest?.id)
                            .padding(8)
                            .background(T3Theme.card, in: RoundedRectangle(cornerRadius: 14))
                            .id("pending-card")
                        }

                        if thread.shell.isRunning {
                            liveWorkCard(thread)
                                .id("work-card")
                        }

                        if let images = detail?.toolImages, !images.isEmpty {
                            Button("Tool images (\(images.count))", systemImage: "photo.stack") {
                                gallery = ImageGallery(thread: thread, images: images, index: 0)
                            }
                            .font(.caption)
                        }

                        if let replies = detail?.queuedReplies, !replies.isEmpty {
                            queuedSection(replies)
                        }

                        composerSection(thread)
                            .id("composer")

                        if let errorMessage {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                Text(errorMessage)
                                    .font(.caption2)
                            }
                            .foregroundStyle(T3Theme.danger)
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(T3Theme.dangerSurface, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 6)
                } else {
                    Text("Thread closed")
                        .foregroundStyle(.secondary)
                }
            }
            .scrollPosition($position)
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    scrollMode = .reading
                    didInitialScroll = true
                } else if phase == .idle, scrollMode == .reading, context.geometry.visibleRect.minY < context.geometry.containerSize.height * 0.65,
                          history.hasOlder, !historyFailed {
                    loadingHistory = true
                }
            }
            .task(id: loadingHistory) {
                if loadingHistory { await loadOlderMessages() }
            }
            .onChange(of: detail?.latestMessages.last?.id) { _, lastId in
                guard !didInitialScroll, lastId != nil else { return }
                didInitialScroll = true
                DispatchQueue.main.async {
                    scrollToInitialTarget(proxy: proxy)
                }
            }
            .onChange(of: completedReply) { _, last in
                // Removing the work card can leave only the composer in view.
                guard let last, scrollMode == .automatic, reply.text.isEmpty, thread?.shell.needsAttention == false else { return }
                DispatchQueue.main.async { proxy.scrollTo(last.id, anchor: .top) }
            }
            .onChange(of: updateAfterSend) { previous, update in
                guard let update, case .following(let submitted) = scrollMode,
                      let target = update.target(after: previous, submitted: submitted) else { return }
                DispatchQueue.main.async {
                    guard updateAfterSend == update else { return }
                    proxy.scrollTo(target, anchor: .top)
                    if target == "pending-card" { scrollMode = .automatic }
                }
            }
            .onAppear {
                store.recordVisit(threadId: threadId)
                if DemoData.isEnabled {
                    let screen = ProcessInfo.processInfo.environment["WRISTTHREADS_SCREEN"]
                    if screen == "models" {
                        showModelPicker = true
                    } else if screen == "composer" {
                        didInitialScroll = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            proxy.scrollTo("composer", anchor: .bottom)
                        }
                        return
                    }
                }
                if !didInitialScroll && detail != nil {
                    didInitialScroll = true
                    DispatchQueue.main.async {
                        scrollToInitialTarget(proxy: proxy)
                    }
                }
            }
        }
        .navigationTitle(thread?.projectTitle ?? "Thread")
        .toolbar {
            if thread != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showActionsSheet = true
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Thread actions")
                }
            }
        }
        .sheet(item: $gallery) { gallery in
            ImageViewer(gallery: gallery, cache: store.imageCache)
        }
        .sheet(isPresented: $showSnooze) {
            if let thread {
                SnoozeSheet(thread: thread) { until in
                    runAction {
                        try await store.snooze(thread, until: until)
                    }
                }
            }
        }
        .sheet(isPresented: $showModelPicker) {
            if let thread {
                ModelPickerSheet(
                    store: store,
                    environmentId: thread.environmentId,
                    currentSelection: selectedModel ?? thread.shell.modelSelection
                ) { picked in
                    selectedModel = picked
                }
            }
        }
        .sheet(isPresented: $showActionsSheet) {
            if let thread {
                ThreadActionsSheet(
                    thread: thread,
                    isBusy: isBusy,
                    onSettle: {
                        showActionsSheet = false
                        runAction { try await store.settle(thread) }
                    },
                    onReopen: {
                        showActionsSheet = false
                        runAction { try await store.unsettle(thread) }
                    },
                    onSnooze: {
                        showActionsSheet = false
                        showSnooze = true
                    },
                    onWake: {
                        showActionsSheet = false
                        runAction { try await store.unsnooze(thread) }
                    },
                    onStop: {
                        showActionsSheet = false
                        runAction { try await store.stop(thread) }
                    },
                    onRefresh: {
                        showActionsSheet = false
                        Task { await reloadDetail() }
                    }
                )
            }
        }
        .sheet(item: $deliveryChoice) { target in
            ScrollView {
                VStack(spacing: 6) {
                    if let runId = target.shell.steerableRunId {
                        Button("Steer now") {
                            deliveryChoice = nil
                            sendDraft(target, delivery: .steer(runId: runId))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(T3Theme.primary)
                    } else {
                        Text("Steering unavailable for this turn.").font(.caption2)
                    }
                    Button("Queue next") {
                        deliveryChoice = nil
                        sendDraft(target, delivery: .queue)
                    }
                    Text(reply.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Cancel", role: .cancel) { deliveryChoice = nil }
                }
            }
        }
        .alert("Remove queued reply?", isPresented: Binding(
            get: { queuedToCancel != nil }, set: { if !$0 { queuedToCancel = nil } }
        ), presenting: queuedToCancel) { queued in
            Button("Remove", role: .destructive) {
                guard let thread else { return }
                runAction {
                    try await store.cancelQueuedReply(queued, in: thread)
                    deliveryNotice = nil
                    await reloadDetail()
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { queued in
            Text(queued.text)
        }
        .task(id: thread?.shell.detailRefreshKey) {
            // Every state change (including running -> completed) gets one immediate fetch.
            await reloadDetail()
            if DemoData.isEnabled {
                let screen = ProcessInfo.processInfo.environment["WRISTTHREADS_SCREEN"]
                if screen == "finishing" || screen == "questions", let thread, thread.shell.isRunning {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    store.finishDemoRun(thread)
                }
                return
            }
            while !Task.isCancelled, thread?.shell.isRunning == true {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard !Task.isCancelled, thread?.shell.isRunning == true else { return }
                await reloadDetail()
            }
        }
    }

    // MARK: - Header (T3 iOS style)

    private func header(_ thread: WatchThread) -> some View {
        let statusColor = T3Theme.statusColor(for: thread.statusVisual)

        return VStack(alignment: .leading, spacing: 5) {
            Text(thread.title)
                .font(.headline)
                .foregroundStyle(T3Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: thread.statusIcon)
                        .font(.system(size: 10, weight: .semibold))
                    if thread.statusVisual == .working, let start = thread.workingStartedDate {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(T3DateParser.elapsedShort(from: start, to: ctx.date))
                                .monospacedDigit()
                        }
                    } else {
                        Text(thread.statusText)
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(statusColor.opacity(0.15), in: Capsule())

                if let branch = thread.shell.branch, !branch.isEmpty {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(T3Theme.secondary)
                        .lineLimit(1)
                } else {
                    Text(thread.environmentLabel)
                        .font(.caption2)
                        .foregroundStyle(T3Theme.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Messages (T3 iOS ThreadFeed: right-aligned dark user pills + flat Markdown assistant prose)

    @ViewBuilder
    private func messageSection(_ thread: WatchThread) -> some View {
        if history.hasOlder {
            Button {
                scrollMode = .reading
                loadingHistory = true
            } label: {
                Group {
                    if loadingHistory {
                        ProgressView().accessibilityLabel("Loading earlier messages")
                    } else {
                        Text(historyFailed ? "Retry history" : "Earlier messages")
                            .font(.caption.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loadingHistory)
        }
        let messages = history.visible
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(messages) { msg in
                    let isLast = msg.id == messages.last?.id
                    messageRow(
                        thread: thread,
                        id: msg.id,
                        images: msg.images,
                        role: msg.role,
                        rawText: msg.text,
                        defaultExpanded: isLast
                    )
                    .id(msg.id)
                }
            }
        } else if let fallback = thread.shell.latestVisibleMessage,
                  !fallback.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messageRow(
                thread: thread,
                id: fallback.id,
                images: [],
                role: fallback.role,
                rawText: fallback.text,
                defaultExpanded: true
            )
            .id(fallback.id)
        } else if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        if let loadError {
            VStack(alignment: .leading, spacing: 5) {
                Label("Couldn’t refresh. \(loadError)", systemImage: "wifi.exclamationmark")
                    .font(.caption2)
                    .foregroundStyle(T3Theme.approval)
                Button("Retry") {
                    Task { await reloadDetail() }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private func messageRow(
        thread: WatchThread,
        id: String,
        images: [ThreadImage],
        role: String,
        rawText: String,
        defaultExpanded: Bool
    ) -> some View {
        let expanded = defaultExpanded != expandedMessageIds.contains(id)
        let content = WatchMarkdownView(markdown: rawText, attachments: images, isExpanded: expanded,
                                        onToggle: { toggleExpanded(id) }) { pictures, index in
            let selection = ImageGallery(thread: thread, images: pictures, index: index)
            ThreadImageView(gallery: selection, cache: store.imageCache) {
                gallery = selection
            }
            .id(selection.request)
        }
        if role == "user" {
            HStack {
                Spacer(minLength: 14)
                content
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(T3Theme.cardElevated, in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(T3Theme.border, lineWidth: 1))
            }
        } else {
            content.padding(.horizontal, 2)
        }
    }

    private func toggleExpanded(_ id: String) {
        if expandedMessageIds.contains(id) {
            expandedMessageIds.remove(id)
        } else {
            expandedMessageIds.insert(id)
        }
    }

    private func scrollToInitialTarget(proxy: ScrollViewProxy) {
        if detail?.pendingRequest != nil || detail?.hasUnresolvedRequest == true || thread?.shell.needsAttention == true {
            proxy.scrollTo("pending-card", anchor: .top)
        } else if let msgs = detail?.latestMessages, msgs.count > 1 || history.hasOlder, let last = msgs.last {
            proxy.scrollTo(last.id, anchor: .top)
        }
    }

    // MARK: - Live Work Card (Elapsed time + Thinking + Current tool call)

    private func liveWorkCard(_ thread: WatchThread) -> some View {
        let start = thread.workingStartedDate ?? thread.updatedDate
        let work = detail?.activeWork

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(T3Theme.working)
                    .frame(width: 14, height: 14)
                    .fixedSize()
                Text("Working")
                    .accessibilityIdentifier("live-work-title")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(T3Theme.working)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(T3DateParser.elapsedShort(from: start, to: ctx.date))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(T3Theme.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if let thinking = work?.thinkingText, !thinking.isEmpty {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(T3Theme.secondary)
                        .padding(.top, 1)
                    Text(thinking)
                        .font(.caption2)
                        .italic()
                        .foregroundStyle(T3Theme.secondary)
                        .lineLimit(2)
                }
            }

            if let tool = work?.currentTool {
                HStack(spacing: 5) {
                    Image(systemName: tool.icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tool.isRunning ? T3Theme.working : T3Theme.secondary)
                    Text(tool.label)
                        .font(tool.isMonospace ? .system(size: 10, design: .monospaced) : .caption2.weight(.medium))
                        .foregroundStyle(T3Theme.foreground.opacity(0.9))
                        .lineLimit(2)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(T3Theme.screen, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(T3Theme.borderSubtle, lineWidth: 1)
                )
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 13)
                .fill(T3Theme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(T3Theme.border, lineWidth: 1)
                )
        )
    }

    private func queuedSection(_ replies: [QueuedReply]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Queued (\(replies.count))").font(.caption2.bold()).foregroundStyle(T3Theme.secondary)
            ForEach(replies) { queued in
                Button {
                    queuedToCancel = queued
                } label: {
                    HStack {
                        Text(queued.text).font(.caption).lineLimit(3).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Cancel queued reply, \(queued.text)")
                .disabled(isBusy || loadError != nil)
            }
        }
    }

    // MARK: - Bottom T3 Composer (Reply box + Dictate + Send/Stop + Model picker)

    private func composerSection(_ thread: WatchThread) -> some View {
        let trimmed = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSelection = selectedModel ?? thread.shell.modelSelection
        let activeModelName = activeSelection?.composerLabel(in: store.modelsByEnv[thread.environmentId] ?? []) ?? "Model"

        return VStack(alignment: .leading, spacing: 6) {
            if let deliveryNotice {
                Text(deliveryNotice).font(.caption2).foregroundStyle(T3Theme.done)
            }
            TextField("Reply…", text: $reply.text)
                .onChange(of: reply.text) { _, text in
                    if !text.isEmpty { deliveryNotice = nil }
                }
                .onSubmit {
                    requestSend(thread)
                }

            HStack(spacing: 6) {
                TextFieldLink(prompt: Text("Dictate reply")) {
                    Image(systemName: "mic.fill")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                } onSubmit: { dictated in
                    let clean = dictated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    reply.text = clean
                    requestSend(thread)
                }
                .buttonStyle(.bordered)
                .tint(T3Theme.secondary)
                .disabled(isBusy)

                if thread.shell.isRunning && trimmed.isEmpty {
                    Button(role: .destructive) {
                        runAction {
                            try await store.stop(thread)
                            await reloadDetail()
                        }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .labelStyle(.iconOnly)
                            .font(.footnote.weight(.bold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(T3Theme.danger)
                    .disabled(isBusy)
                } else {
                    Button {
                        requestSend(thread)
                    } label: {
                        Label("Send", systemImage: "arrow.up")
                            .labelStyle(.iconOnly)
                            .font(.footnote.weight(.bold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(T3Theme.primary)
                    .disabled(isBusy || trimmed.isEmpty)
                }
            }

            // Model picker chip with provider icon (mirrors T3 iOS ComposerModelControl)
            Button {
                showModelPicker = true
            } label: {
                HStack(spacing: 6) {
                    ProviderModelIcon(
                        provider: activeSelection?.resolvedInstanceId ?? thread.shell.providerInstanceId,
                        modelSlug: activeSelection?.model,
                        size: 16
                    )
                    Text(activeModelName)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(3)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(T3Theme.secondary)
                }
                .foregroundStyle(T3Theme.foreground.opacity(0.92))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(T3Theme.cardElevated, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 15)
                .fill(T3Theme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 15)
                        .stroke(T3Theme.border, lineWidth: 1)
                )
        )
    }

    // MARK: - Helpers

    private func followAfterSend(requestID: String? = nil) {
        didInitialScroll = true
        scrollMode = .following(submittedRequest: requestID)
    }

    private func requestSend(_ thread: WatchThread) {
        guard !isBusy, !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let current = store.thread(for: thread.id) else { return }
        if current.shell.needsDeliveryChoice {
            deliveryChoice = current
        } else {
            sendDraft(current, delivery: .start)
        }
    }

    private func sendDraft(_ thread: WatchThread, delivery: ReplyDelivery) {
        guard !isBusy, let message = reply.beginSend() else { return }
        let modelToUse = selectedModel
        runAction(successHaptic: false) {
            do {
                var acceptedKey: ThreadShell.DetailRefreshKey?
                try await store.sendMessage(thread, text: message, delivery: delivery, modelSelection: modelToUse) {
                    acceptedKey = self.thread?.shell.detailRefreshKey
                    reply.finishSend(accepted: true)
                    WKInterfaceDevice.current().play(.success)
                    guard reply.text.isEmpty else { return }
                    followAfterSend()
                    switch delivery {
                    case .steer: deliveryNotice = "Steer requested"
                    case .queue: deliveryNotice = "Queue requested"
                    case .start: deliveryNotice = "Sent"
                    }
                }
                // A changed key already starts a detail fetch via .task above.
                if self.thread?.shell.detailRefreshKey == acceptedKey { await reloadDetail() }
            } catch {
                reply.finishSend(accepted: false)
                throw error
            }
        }
    }

    private func loadOlderMessages() async {
        defer { loadingHistory = false }
        guard let thread else { return }
        historyFailed = false
        do {
            // Activity-only pages can be empty. Keep following the cursor, but
            // limit consecutive reads on the Watch for a single scroll gesture.
            for _ in 0..<3 where history.needsPage {
                guard let cursor = history.cursor else { break }
                let page = try await store.loadThreadHistory(for: thread, cursor: cursor)
                guard !Task.isCancelled, cursor == history.cursor else { return }
                try history.prepend(page, for: cursor)
            }
            preserveAfterPrepend = history.revealOlder() || !history.hasOlder
        } catch {
            if !Task.isCancelled { historyFailed = true }
        }
    }

    private func reloadDetail() async {
        guard let thread else { return }
        if detail == nil, let cached = store.cachedDetail(for: thread.id) {
            detail = cached
            history.refresh(cached, preservingPosition: false)
        }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            let fresh = try await store.loadThreadDetail(for: thread)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            history.refresh(fresh, preservingPosition: scrollMode == .reading)
            detail = fresh
            loadError = nil
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            loadError = error.localizedDescription
        }
    }

    private func runAction(successHaptic: Bool = true, _ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        Task {
            defer { isBusy = false }
            do {
                try await work()
                if successHaptic { WKInterfaceDevice.current().play(.success) }
            } catch {
                errorMessage = error.localizedDescription
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }
}

// MARK: - Native Model Picker Sheet

struct ModelPickerSheet: View {
    @Bindable var store: EnvironmentStore
    let environmentId: String
    let currentSelection: ModelSelectionRecord?
    let onSelect: (ModelSelectionRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false

    @State private var query = ""

    var body: some View {
        let models = store.models(for: environmentId)
        let active = models.first { $0.matches(currentSelection) }
        NavigationStack {
            List {
                if let active, let effort = active.effort, let currentSelection {
                    NavigationLink {
                        levels(for: currentSelection, effort: effort)
                    } label: {
                        VStack(alignment: .leading) {
                            Text("Thinking").font(.footnote.weight(.semibold))
                            Text(effort.label(for: currentSelection))
                                .font(.caption).foregroundStyle(T3Theme.primary)
                        }
                    }
                    .accessibilityLabel("Thinking, \(effort.label(for: currentSelection))")
                }
                if models.isEmpty {
                    if isLoading { ProgressView() } else { Text("No models found") }
                } else if models.count > 8 {
                    NavigationLink {
                        List {
                            ForEach(models.filter { item in
                                query.isEmpty || [item.slug, item.displayName, item.providerName].contains {
                                    $0.localizedCaseInsensitiveContains(query)
                                }
                            }) { item in
                                modelRow(item)
                            }
                        }
                        .searchable(text: $query, prompt: "Find model")
                        .navigationTitle("Models")
                    } label: {
                        Label("Find model", systemImage: "magnifyingglass")
                    }
                    let groups = Dictionary(grouping: models, by: \.instanceId)
                    ForEach(groups.keys.sorted(), id: \.self) { id in
                        if let items = groups[id], let first = items.first {
                            NavigationLink {
                                List(items) { modelRow($0) }.navigationTitle(first.providerName)
                            } label: {
                                HStack {
                                    ProviderModelIcon(provider: first.driver, modelSlug: first.slug, size: 18)
                                    Text(first.providerName)
                                    if active?.instanceId == id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                } else {
                    ForEach(models) { modelRow($0) }
                }
            }
            .navigationTitle("Model")
            .task {
                isLoading = true
                await store.loadModels(for: environmentId)
                isLoading = false
            }
        }
    }

    @ViewBuilder
    private func modelRow(_ item: AvailableModel) -> some View {
        let selected = item.matches(currentSelection)
        let selection = selected ? currentSelection ?? item.selection : item.selection
        let row = HStack(spacing: 6) {
            ProviderModelIcon(provider: item.driver, modelSlug: item.slug, size: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.shortName).font(.footnote.weight(.semibold))
                Text(item.providerName).font(.caption2).foregroundStyle(.secondary)
            }
            if selected { Image(systemName: "checkmark").foregroundStyle(T3Theme.primary) }
        }
        if let effort = item.effort {
            NavigationLink { levels(for: selection, effort: effort) } label: { row }
        } else {
            Button { choose(selection) } label: { row }
        }
    }

    private func levels(for selection: ModelSelectionRecord, effort: ThinkingEffort) -> some View {
        let value = selection.effortValue(effort)
        return List {
            Section(selection.shortDisplayName) {
                Button {
                    choose(selection.settingEffort(nil, for: effort))
                } label: {
                    HStack {
                        Text(effort.defaultLabel)
                        if value == nil { Image(systemName: "checkmark") }
                    }
                }
                ForEach(effort.options) { level in
                    Button {
                        choose(selection.settingEffort(level.id, for: effort))
                    } label: {
                        HStack {
                            Text(level.label)
                            if value == level.id { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
        }
        .navigationTitle("Thinking")
    }

    private func choose(_ selection: ModelSelectionRecord) {
        onSelect(selection)
        WKInterfaceDevice.current().play(.click)
        dismiss()
    }
}

private extension ThinkingEffort {
    var defaultLabel: String {
        let level = options.first { $0.id == currentValue } ?? options.first { $0.isDefault == true }
        return level.map { "Default · " + $0.label } ?? "Default"
    }

    func label(for selection: ModelSelectionRecord) -> String {
        guard let value = selection.effortValue(self) else { return defaultLabel }
        return options.first { $0.id == value }?.label ?? value
    }
}

extension ModelSelectionRecord {
    func effortLabel(in models: [AvailableModel]) -> String? {
        let effort = models.first { $0.matches(self) }?.effort
        guard let value = effortValue(effort) else { return nil }
        return effort?.label(for: self) ?? value.capitalized
    }

    func composerLabel(in models: [AvailableModel]) -> String {
        guard let level = effortLabel(in: models) else { return shortDisplayName }
        return shortDisplayName + " · " + level
    }
}

// MARK: - Native Thread Actions Sheet

private struct ThreadActionsSheet: View {
    let thread: WatchThread
    let isBusy: Bool
    let onSettle: () -> Void
    let onReopen: () -> Void
    let onSnooze: () -> Void
    let onWake: () -> Void
    let onStop: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if thread.shell.isSettled {
                    Button(action: onReopen) {
                        Label("Reopen", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(isBusy)
                } else {
                    Button(action: onSettle) {
                        Label("Settle", systemImage: "checkmark.circle")
                            .foregroundStyle(T3Theme.done)
                    }
                    .disabled(isBusy)
                }

                if thread.shell.isSnoozedNow {
                    Button(action: onWake) {
                        Label("Wake", systemImage: "bell")
                            .foregroundStyle(T3Theme.input)
                    }
                    .disabled(isBusy)
                } else {
                    Button(action: onSnooze) {
                        Label("Snooze", systemImage: "clock")
                            .foregroundStyle(T3Theme.input)
                    }
                    .disabled(isBusy)
                }

                if thread.shell.isRunning {
                    Button(role: .destructive, action: onStop) {
                        Label("Stop run", systemImage: "stop.circle")
                    }
                    .disabled(isBusy)
                }

                Button(action: onRefresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .navigationTitle("Actions")
        }
    }
}
