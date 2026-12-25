import SwiftUI

@main
struct ArgoSSHApp: App {
    @StateObject private var serverStore = ServerStore()
    @AppStorage("appearance") private var appearance: AppearanceMode = .system

    var body: some Scene {
        WindowGroup {
            ServerListView()
                .environmentObject(serverStore)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
