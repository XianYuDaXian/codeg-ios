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
        if ProcessInfo.processInfo.arguments.contains("-testTranscript") {
            TranscriptFixture()
        } else if ProcessInfo.processInfo.arguments.contains("-testIslandLab") {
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

#if DEBUG && targetEnvironment(simulator)
private struct TranscriptFixture: View {
    @State private var session = ChatSession.fixture(long: true)
    @State private var inset = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if ProcessInfo.processInfo.arguments.contains("-testAttachments") {
                    PreviewablePhoto(image: UIImage(systemName: "photo")!, title: "只读") { Text("Photo") }
                }
                Button("Short") { session = ChatSession.fixture(long: false) }
                Button("Long") { session = ChatSession.fixture(long: true) }
                Button("Resize") { inset.toggle() }
            }
            ChatContent(session: session, onOpenFolderPicker: {}, onOpenModelConfig: {},
                        onOpenAsyncTasks: {}, onOpenFileLink: { _ in }, onOpenPersonalAgent: { _ in },
                        onOpenConversation: { _ in }, scrollTargetTurnId: .constant(nil),
                        scrollTargetHighlightQuery: .constant(nil))
                .id(ObjectIdentifier(session))
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: inset ? 240 : 0) }
        }
    }
}
#endif
