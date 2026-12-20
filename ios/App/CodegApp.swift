import SwiftUI

@main
struct CodegApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear { ClientLog.shared.observeLifecycle() }
                .environmentObject(model)
                .environment(\.codegPalette, model.appearance.palette)
                .preferredColorScheme(model.appearance.colorScheme)
        }
    }
}
