import SwiftUI
import UIKit
import UserNotifications

final class CodegAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        IslandReply.register()
        UNUserNotificationCenter.current().delegate = ActivityNotificationRelay.shared
        return true
    }
}

@main
struct CodegApp: App {
    @UIApplicationDelegateAdaptor(CodegAppDelegate.self) private var appDelegate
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
