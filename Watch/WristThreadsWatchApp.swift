import SwiftUI
import WidgetKit

@main
struct WristThreadsWatchApp: App {
    private static let statusQueue = DispatchQueue(label: "WristThreads.complication")
    @State private var store = EnvironmentStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ThreadInboxView(store: store)
                .onChange(of: store.complicationStatus, initial: true) { _, status in
                    Self.statusQueue.async {
                        if ComplicationCache.update(status) {
                            WidgetCenter.shared.reloadTimelines(ofKind: ComplicationStatus.kind)
                        }
                    }
                }
                .task {
                    store.requestSyncFromPhone(force: false)
                    await store.connectAll(force: false)
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        store.requestSyncFromPhone(force: false)
                        Task { await store.connectAll(force: false) }
                    case .background:
                        store.disconnectAll()
                    default:
                        break
                    }
                }
        }
    }
}
