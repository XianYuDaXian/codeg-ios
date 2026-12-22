import SwiftUI

@main
struct CodegIslandDebugApp: App {
    @StateObject private var controller = IslandDebugController.shared

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
                .onOpenURL { url in
                    controller.handleOpenURL(url)
                }
        }
    }
}
