import SwiftUI
import WatchKit

/// Full-screen vertical paging deck for clearing pending approvals and user questions.
struct PendingDeckView: View {
    @Bindable var store: EnvironmentStore
    let initialThreadId: String?

    @Environment(\.dismiss) private var dismiss
    @State private var selectedId: String = ""

    private var pendingThreads: [WatchThread] {
        store.needsYouThreads
    }

    var body: some View {
        Group {
            if pendingThreads.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    Text("All clear")
                        .font(.headline)
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                }
            } else {
                TabView(selection: $selectedId) {
                    ForEach(Array(pendingThreads.enumerated()), id: \.element.id) { index, thread in
                        PendingCardView(
                            store: store,
                            thread: thread,
                            positionText: "\(index + 1) / \(pendingThreads.count)"
                        )
                        .tag(thread.id)
                    }
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .onAppear {
            selectedId = initialThreadId ?? pendingThreads.first?.id ?? ""
        }
        .onChange(of: selectedId) { _, id in store.recordVisit(threadId: id) }
        .onChange(of: pendingThreads.map(\.id)) { _, ids in
            if ids.isEmpty {
                dismiss()
            } else if !ids.contains(selectedId), let first = ids.first {
                selectedId = first
            }
        }
    }
}

private struct PendingCardView: View {
    @Bindable var store: EnvironmentStore
    let thread: WatchThread
    let positionText: String

    @State private var detail: LoadedThreadDetail?
    @State private var isLoading = false
    @State private var isSubmitting = false

    var body: some View {
        ScrollViewReader { proxy in
            card(proxy)
        }
        .task(id: thread.shell.pendingRuntimeRequest?.id) { await reload() }
    }

    private func card(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    HStack(spacing: 3) {
                        Image(systemName: thread.statusIcon)
                        Text(thread.statusText)
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(T3Theme.statusColor(for: thread.statusVisual).opacity(0.18), in: Capsule())
                    .foregroundStyle(T3Theme.statusColor(for: thread.statusVisual))

                    Spacer()

                    Text(positionText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(T3Theme.secondary)
                }

                Text(thread.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(T3Theme.foreground)
                    .lineLimit(1)

                Text(thread.projectTitle == thread.environmentLabel ? thread.projectTitle : "\(thread.projectTitle) · \(thread.environmentLabel)")
                    .font(.caption2)
                    .foregroundStyle(T3Theme.secondary)
                    .lineLimit(1)

                if isLoading && detail == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    PendingRequestView(
                        store: store, thread: thread, request: detail?.pendingRequest,
                        isBusy: $isSubmitting, refresh: reload,
                        scrollToQuestion: { proxy.scrollTo("pending-card", anchor: .top) }
                    )
                    .id(detail?.pendingRequest?.requestId)
                    .id("pending-card")
                    .disabled(isLoading)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(T3Theme.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(T3Theme.border, lineWidth: 1)
                    )
            )
        }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let fresh = try? await store.loadThreadDetail(for: thread)
        if !Task.isCancelled { detail = fresh }
    }
}
