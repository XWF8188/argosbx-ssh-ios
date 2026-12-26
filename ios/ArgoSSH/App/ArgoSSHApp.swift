import SwiftUI

@main
struct ArgoSSHApp: App {
    @StateObject private var serverStore = ServerStore()
    @StateObject private var aiStore = AIStore()
    @AppStorage("appearance") private var appearance: AppearanceMode = .system

    var body: some Scene {
        WindowGroup {
            ServerListView()
                .environmentObject(serverStore)
                .environmentObject(aiStore)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
