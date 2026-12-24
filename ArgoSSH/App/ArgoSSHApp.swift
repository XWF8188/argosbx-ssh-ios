import SwiftUI

@main
struct ArgoSSHApp: App {
    @StateObject private var serverStore = ServerStore()

    var body: some Scene {
        WindowGroup {
            ServerListView()
                .environmentObject(serverStore)
        }
    }
}
