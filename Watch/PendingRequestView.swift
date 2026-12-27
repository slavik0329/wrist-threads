import SwiftUI
import WatchKit

/// Both the deck and the conversation use the same request and submission rules.
struct PendingRequestView: View {
    let store: EnvironmentStore
    let thread: WatchThread
    let request: ResolvedPendingRequest?
    @Binding var isBusy: Bool
    let refresh: () async -> Void
    let scrollToQuestion: () -> Void
    var onSubmitted: (String) -> Void = { _ in }

    @State private var submitted = false
    @State private var errorMessage: String?
    @State private var expanded = false
    @State private var draft = QuestionDraft()
    @State private var page = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if submitted {
                Label("Sent", systemImage: "checkmark.circle")
                    .foregroundStyle(T3Theme.done)
            } else if let request, matchesCurrentRequest(request) {
                switch request.kind {
                case .approval(let prompt, let reason, let options):
                    approval(prompt, reason: reason, options: options, id: request.requestId)
                case .userInput(let questions):
                    if questions.indices.contains(page) {
                        question(questions[page], in: questions, id: request.requestId)
                    }
                }
            } else {
                Text("Request details unavailable.")
                    .font(.caption)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
            }
            if isBusy && !submitted {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption2).foregroundStyle(T3Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(isBusy)
    }

    private func matchesCurrentRequest(_ request: ResolvedPendingRequest) -> Bool {
        guard let summary = thread.shell.pendingRuntimeRequest else { return true }
        guard summary.id == request.requestId else { return false }
        switch request.kind {
        case .approval: return !summary.isQuestion
        case .userInput: return summary.isQuestion
        }
    }

    @ViewBuilder
    private func approval(_ prompt: String, reason: String?, options: [ApprovalOptionRecord], id: String) -> some View {
        let collapsed = !expanded && (prompt.count > 90 || prompt.filter(\.isNewline).count >= 4)
        Text(verbatim: prompt)
            .font(.system(.caption2, design: .monospaced))
            .lineLimit(collapsed ? 4 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(T3Theme.screen, in: RoundedRectangle(cornerRadius: 8))
        if collapsed {
            Button("Show full request") { expanded = true }
        } else {
            if let reason, !reason.isEmpty, reason != prompt {
                Text(reason).font(.caption2).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(options, id: \.decision) { option in
                if let warning = option.warning, !warning.isEmpty {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(T3Theme.approval)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    submit {
                        try await store.respondApproval(thread, requestId: id, decision: option.decision,
                                                        onAccepted: markSubmitted)
                    }
                } label: {
                    Text(option.label).font(.footnote.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(["decline", "cancel"].contains(option.decision) ? T3Theme.danger : T3Theme.primary)
            }
        }
    }

    @ViewBuilder
    private func question(_ item: UserInputQuestionRecord, in questions: [UserInputQuestionRecord], id: String) -> some View {
        let multi = item.multiSelect == true
        let immediate = questions.count == 1 && !multi
        let last = page == questions.count - 1
        if questions.count > 1 {
            Text("Question \(page + 1) of \(questions.count)")
                .font(.caption2.bold()).foregroundStyle(T3Theme.input)
        }
        if let header = item.header, !header.isEmpty, header != item.question {
            Text(header).font(.caption2.bold()).foregroundStyle(T3Theme.input)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text(item.question).font(.footnote.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        if multi {
            let minimum = item.minSelections ?? 1
            Text(minimum > 1 ? "Select at least \(minimum)" : "Select all that apply")
                .font(.caption2).foregroundStyle(.secondary)
        }
        ForEach(item.options, id: \.self) { option in
            let value = option.value ?? option.label
            let selected = draft.isSelected(value, for: item)
            Button {
                draft.select(value, for: item)
                if immediate { sendAnswers(questions, id: id) }
            } label: {
                HStack {
                    if !immediate {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? T3Theme.input : T3Theme.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.label).font(.caption.weight(.semibold))
                        if let note = option.description, !note.isEmpty, note != option.label {
                            Text(note).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel(option.label)
            .accessibilityHint(option.description ?? "")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        let canType = item.acceptsText
        if canType {
            TextField(item.options.isEmpty ? "Answer" : "Other answer", text: Binding(
                get: { draft.text(for: item) },
                set: { draft.setText($0, for: item) }
            ))
            .id(item.id)
        } else if item.options.isEmpty {
            Text("No choices available.").font(.caption)
            Button("Refresh") { Task { await refresh() } }
        }
        if !immediate || canType {
            if page > 0 {
                Button("Back") { move(to: page - 1) }
                    .accessibilityLabel("Previous question")
            }
            Button(last ? "Send" : "Next") {
                if last { sendAnswers(questions, id: id) }
                else { move(to: page + 1) }
            }
            .buttonStyle(.borderedProminent)
            .tint(T3Theme.primary)
            .accessibilityLabel(last ? "Send answers" : "Next question")
            .disabled(draft.answer(for: item) == nil)
        }
    }

    private func move(to index: Int) {
        errorMessage = nil
        page = index
        DispatchQueue.main.async { scrollToQuestion() }
    }

    private func sendAnswers(_ questions: [UserInputQuestionRecord], id: String) {
        guard let answers = draft.answers(for: questions) else { return }
        submit { try await store.respondUserInput(thread, requestId: id, answers: answers, onAccepted: markSubmitted) }
    }

    private func markSubmitted() {
        submitted = true
        if let request { onSubmitted(request.requestId) }
        WKInterfaceDevice.current().play(.success)
    }

    private func submit(_ send: @escaping () async throws -> Void) {
        guard !isBusy, !submitted else { return }
        isBusy = true
        errorMessage = nil
        Task {
            defer { isBusy = false }
            do {
                try await send()
                // Both parent views reload when the pending request changes.
                if store.thread(for: thread.id)?.shell.pendingRuntimeRequest?.id == thread.shell.pendingRuntimeRequest?.id {
                    await refresh()
                }
            } catch {
                errorMessage = error.localizedDescription
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }
}
