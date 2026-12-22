import SwiftUI
import UIKit
import UserNotifications

final class CodegAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = ActivityNotificationRelay.shared
        return true
    }
}

@main
struct CodegApp: App {
    @UIApplicationDelegateAdaptor(CodegAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    @ViewBuilder private var content: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-testIslandLab") {
            NavigationStack { DiagnosticsView() }.onAppear { model.liveActivityEnabled = true }
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            content
                .onAppear { ClientLog.shared.observeLifecycle() }
                .environmentObject(model)
                .environment(\.codegPalette, model.appearance.palette)
                .preferredColorScheme(model.appearance.colorScheme)
        }
    }
}
