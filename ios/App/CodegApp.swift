import SwiftUI

@main
struct CodegApp: App {
    @StateObject private var shell = CodegWebController()

    var body: some Scene {
        WindowGroup {
            RootView(shell: shell)
        }
    }
}
