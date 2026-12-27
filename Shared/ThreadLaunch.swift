import Foundation

struct ProjectVisit: Codable {
    let projectId: String
    let date: Date
}

struct ProjectDestination: Hashable {
    let environmentId: String
    let environmentLabel: String
    /// nil means a new T3-managed folder, resolved only when sending.
    let project: ProjectShell?

    init(_ environment: PairedEnvironment, project: ProjectShell? = nil) {
        environmentId = environment.id
        environmentLabel = environment.label
        self.project = project
    }
}

/// One launch includes the first message. Keep its IDs across retries in case
/// T3 accepted the request but the phone lost the acknowledgement.
struct ThreadLaunch: Sendable {
    enum Workspace: String, CaseIterable, Sendable {
        case current = "Current Branch"
        case worktree = "New Worktree"

        var strategy: [String: String] {
            switch self {
            case .current: return ["type": "root"]
            case .worktree: return ["type": "worktree", "baseRef": "HEAD"]
            }
        }
    }

    let workspace: Workspace
    let environmentId: String
    let projectId: String
    let text: String
    let model: ModelSelectionRecord
    private let instanceId: String
    let commandId: String
    let threadId: String
    let messageId: String

    init(
        environmentId: String,
        projectId: String,
        text: String,
        model: ModelSelectionRecord?,
        workspace: Workspace = .current,
        retrying previous: ThreadLaunch? = nil
    ) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RPCError.serverFailure("Enter a first message.")
        }
        guard let model, let instance = model.resolvedInstanceId,
              !instance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !model.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RPCError.serverFailure("Choose a model.")
        }
        if let previous, previous.environmentId == environmentId, previous.projectId == projectId,
           previous.text == trimmed, previous.instanceId == instance, previous.model.model == model.model,
           previous.model.options == model.options, previous.workspace == workspace {
            self = previous
            return
        }
        self.workspace = workspace
        self.environmentId = environmentId
        self.projectId = projectId
        self.text = trimmed
        self.model = model
        instanceId = instance
        commandId = T3Commands.newCommandId()
        threadId = UUID().uuidString.lowercased()
        messageId = UUID().uuidString.lowercased()
    }

    var title: String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= 72 ? line : String(line.prefix(71)) + "…"
    }

    /// Input to orchestration.launchThread, which creates the thread and its
    /// initial run together.
    var payload: [String: Any] {
        [
            "commandId": commandId,
            "creationSource": "mobile",
            "threadId": threadId,
            "projectId": projectId,
            "title": title,
            "generateTitle": true,
            "modelSelection": model.payload,
            "runtimeMode": "full-access",
            "interactionMode": "default",
            "workspaceStrategy": workspace.strategy,
            "initialMessage": ["messageId": messageId, "text": text, "attachments": []] as [String: Any],
        ]
    }

    /// Show the accepted message immediately, even if the next Watch poll is offline.
    func initialShell(now: Date = Date()) -> ThreadShell {
        let timestamp = T3DateParser.formatISO(now)
        return ThreadShell(
            id: threadId, projectId: projectId, title: title, status: "preparing",
            providerInstanceId: instanceId, modelSelection: model,
            activeRunId: nil, activityRunStatus: nil, pendingRuntimeRequest: nil,
            latestVisibleMessage: LatestMessageSummary(id: messageId, role: "user", text: text, updatedAt: timestamp),
            lastError: nil, updatedAt: timestamp, createdAt: timestamp,
            archivedAt: nil, settledOverride: nil, settledAt: nil, snoozedUntil: nil,
            pinnedAt: nil, deletedAt: nil, lineage: nil, hasActionableProposedPlan: nil
        )
    }
}

/// Only the acknowledgement needs to cross WatchConnectivity, not the full projection.
struct ThreadLaunchReceipt: Codable, Sendable {
    let threadId: String
    let sequence: Int?

    static func decode(_ data: Data?, expectedThreadId: String) throws -> Self {
        guard let data, let receipt = try? JSONDecoder().decode(Self.self, from: data),
              receipt.threadId == expectedThreadId else {
            throw RPCError.serverFailure("Couldn’t confirm the new thread. Check the inbox or retry.")
        }
        return receipt
    }
}
