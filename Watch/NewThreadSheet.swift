import SwiftUI
import WatchKit

struct NewThreadSheet: View {
    @Bindable var store: EnvironmentStore
    let onStarted: (String) -> Void

    var body: some View {
        let machines = store.newThreadEnvironments
        let recent = store.lastViewedProject
        NavigationStack {
            List {
                if machines.count == 1, let machine = machines.first {
                    NavigationLink(value: ProjectDestination(machine)) { noProject }
                } else {
                    NavigationLink {
                        List(machines) { machine in
                            NavigationLink {
                                composer(ProjectDestination(machine))
                            } label: {
                                Label(machine.label, systemImage: "desktopcomputer")
                            }
                            .accessibilityLabel("No Project on \(machine.label)")
                        }
                        .navigationTitle("No Project")
                    } label: { noProject }
                }

                if let recent {
                    projectRow(recent, recent: true)
                }
                ForEach(machines) { env in
                    let projects = store.projectsByEnv[env.id] ?? []
                    let others = projects.filter { env.id != recent?.environmentId || $0.id != recent?.project?.id }
                    if !others.isEmpty || projects.isEmpty {
                        Section(env.label) {
                            ForEach(others) { project in
                                projectRow(ProjectDestination(env, project: project))
                            }
                            if projects.isEmpty { emptyProjects(for: env) }
                        }
                    }
                }
            }
            .navigationTitle("New Thread")
            .navigationDestination(for: ProjectDestination.self, destination: composer)
            .refreshable { await store.refreshAllHTTP() }
        }
    }

    private func composer(_ destination: ProjectDestination) -> some View {
        NewThreadComposer(
            store: store, environmentId: destination.environmentId,
            environmentLabel: destination.environmentLabel, project: destination.project, onStarted: onStarted
        )
    }

    private var noProject: some View {
        Label("No Project", systemImage: "bubble.left")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(T3Theme.foreground, T3Theme.primary)
    }

    @ViewBuilder
    private func projectRow(_ destination: ProjectDestination, recent: Bool = false) -> some View {
        if let project = destination.project {
            NavigationLink(value: destination) {
                HStack(spacing: 7) {
                    ProjectBadgeView(title: project.title, icon: project.projectIcon, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.title).font(.footnote.weight(.medium)).lineLimit(2)
                        if recent {
                            Text("Recent · \(destination.environmentLabel)")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func emptyProjects(for env: PairedEnvironment) -> some View {
        if store.healthByEnv[env.id] == .connecting {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if case .error(let reason) = store.healthByEnv[env.id] {
                    Text(reason).foregroundStyle(T3Theme.approval)
                } else {
                    Text("No active projects. Add one in T3 Code.").foregroundStyle(.secondary)
                }
                Button("Refresh") { Task { await store.refreshEnvironment(env) } }
            }
            .font(.footnote)
        }
    }
}

private struct NewThreadComposer: View {
    @Bindable var store: EnvironmentStore
    let environmentId: String
    let environmentLabel: String
    let project: ProjectShell?
    let onStarted: (String) -> Void

    @State private var text = ""
    @State private var model: ModelSelectionRecord?
    @State private var workspace = ThreadLaunch.Workspace.current
    @State private var showWorkspace = false
    @State private var showModels = false
    @State private var isSending = false
    @State private var lastAttempt: ThreadLaunch?
    @State private var errorMessage: String?

    var body: some View {
        let catalog = store.modelsByEnv[environmentId] ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if let project {
                        ProjectBadgeView(title: project.title, icon: project.projectIcon, size: 18)
                    }
                    let title = Text(project?.title ?? "No Project").font(.footnote.weight(.semibold))
                    let machine = Text(environmentLabel).font(.caption2).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) {
                            title.fixedSize()
                            Spacer(minLength: 0)
                            machine.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            title
                            machine
                        }
                    }
                }
                .padding(.horizontal, 1)

                TextField("First message…", text: $text, axis: .vertical)
                    .accessibilityHint("Dictate or type, then review before sending.")

                HStack(spacing: 6) {
                    Button {
                        showModels = true
                    } label: {
                        HStack(spacing: 5) {
                            ProviderModelIcon(provider: model?.resolvedInstanceId, modelSlug: model?.model, size: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model?.shortDisplayName ?? "Model")
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.8)
                                if let level = model?.effortLabel(in: catalog) {
                                    Text(level).font(.caption2).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(minHeight: 44)
                        .background(T3Theme.cardElevated, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Model, \(model?.composerLabel(in: catalog) ?? "Choose model")")

                    Button(action: start) {
                        Group {
                            if isSending {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.up").font(.title3.bold())
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(T3Theme.primary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send")
                    .disabled(model == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(T3Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if project == nil {
                    Text("New folder · Full Access").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                } else {
                    Button {
                        showWorkspace = true
                    } label: {
                        HStack {
                            Image(systemName: workspace == .current ? "arrow.triangle.branch" : "folder.badge.plus")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(workspace.rawValue).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                                Text("Full Access").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                    }
                    .accessibilityLabel("Workspace, " + workspace.rawValue)
                    .accessibilityValue("Full Access")
                }
            }
            .disabled(isSending)
        }
        .navigationTitle("New Thread")
        .navigationBarBackButtonHidden(isSending)
        .interactiveDismissDisabled(isSending)
        .onAppear {
            if let project { store.recordVisit(projectId: project.id, environmentId: environmentId) }
            if model == nil {
                model = store.suggestedModel(for: project, environmentId: environmentId)
            }
        }
        .sheet(isPresented: $showWorkspace) {
            NavigationStack {
                List {
                    ForEach(ThreadLaunch.Workspace.allCases, id: \.self) { choice in
                        Button {
                            workspace = choice
                            showWorkspace = false
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(choice.rawValue).font(.footnote.bold())
                                    if choice == workspace { Image(systemName: "checkmark") }
                                }
                                Text(choice == .current ? "Use the project folder." : "Start from the current commit in a separate folder.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .navigationTitle("Workspace")
            }
        }
        .sheet(isPresented: $showModels) {
            ModelPickerSheet(store: store, environmentId: environmentId, currentSelection: model) {
                model = $0
            }
        }
    }

    private func start() {
        guard !isSending else { return }
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                let idForLaunch: String
                if let project {
                    idForLaunch = project.id
                } else {
                    idForLaunch = try await store.ensureScratchProject(environmentId: environmentId)
                }
                let launch = try ThreadLaunch(
                    environmentId: environmentId, projectId: idForLaunch,
                    text: text, model: model, workspace: workspace, retrying: lastAttempt
                )
                lastAttempt = launch
                let id = try await store.startThread(launch)
                WKInterfaceDevice.current().play(.success)
                onStarted(id)
            } catch {
                errorMessage = error.localizedDescription
                WKInterfaceDevice.current().play(.failure)
            }
        }
    }
}
