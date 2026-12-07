import BackgroundTasks
import SwiftUI
import UIKit

@main struct TolkPhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("phoneAppearance") private var appearance = PhoneAppearance.system
    @State private var store = PhoneStore()
    @State private var settingsPresented = false

    var body: some Scene {
        let store = store
        WindowGroup {
            PhoneHomeView(store: store) { settingsPresented = true }
                .sheet(isPresented: $settingsPresented) {
                    PhoneSettingsView(store: store, appearance: $appearance).tint(phoneAccent)
                }
                .preferredColorScheme(appearance.colorScheme)
                .alert("Толк", isPresented: Binding(
                    get: { store.errorMessage != nil },
                    set: { if !$0 { store.errorMessage = nil } }
                )) {
                    Button("ОК", role: .cancel) { store.errorMessage = nil }
                } message: { Text(store.errorMessage ?? "") }
                .task(id: scenePhase) {
                    if scenePhase == .active {
                        await store.refreshNotifications()
                        await store.cloud.run()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { PhoneAppRefresh.schedule(connected: store.cloud.folderName != nil) }
                }
        }
        .backgroundTask(.appRefresh(PhoneAppRefresh.identifier)) {
            await PhoneAppRefresh.run(store)
        }
    }
}

@MainActor private enum PhoneAppRefresh {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "local.takt.phone") + ".refresh" }

    static func schedule(connected: Bool) {
        guard connected, UIApplication.shared.backgroundRefreshStatus == .available else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run(_ store: PhoneStore) async {
        guard store.cloud.folderName != nil else { return }
        schedule(connected: true)
        await store.synchronize()
    }
}
