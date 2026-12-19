import ActivityKit
import Foundation
import UIKit
import UserNotifications

/// Local Live Activities and local notifications for one Codeg install.
///
/// The shell injects `serverId` before `activity.update`. Cross-server
/// switching stays in the shell: `open` only parses `codeg://session/...`
/// and emits `session.open`. No APNs registration and no push token upload.
@MainActor
final class ActivityCoordinator {
    private let emit: NativeEmit
    private let relay = ActivityNotificationRelay()
    private let session: URLSession
    private var activities: [String: Activity<CodegActivityAttributes>] = [:]
    private var known: [String: KnownActivity] = [:]
    private var notificationIds: [String: String] = [:]
    private var credentials: ServerCredentials?
    private var observers: [NSObjectProtocol] = []
    private var chain: Task<Void, Never>?
    private var generation = 0
    private var syncing = false
    private var askedNotificationAuth = false

    init(emit: @escaping NativeEmit, session: URLSession? = nil) {
        self.emit = emit
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
        relay.onOpen = { [weak self] url in
            self?.open(url)
        }
        claimNotificationDelegateIfVacant()
        adoptExisting()
        observeLifecycle()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// `activity.update` applies one phase. `activity.configure` stores the
    /// current server's base URL and bearer token. `activity.sync` and
    /// returning to the foreground GET `/api/ios/activities`. `activity.suspend`
    /// marks islands stale. Any other type is ignored.
    func handle(_ type: String, id: String, payload: [String: Any]) {
        _ = id
        claimNotificationDelegateIfVacant()
        switch type {
        case "activity.update":
            guard let update = ActivityUpdate(payload: payload) else { return }
            enqueue { [weak self] in
                await self?.apply(update, source: .live)
            }
        case "activity.configure":
            guard let next = ServerCredentials(payload: payload) else { return }
            credentials = next
            enqueue { [weak self] in
                await self?.syncFromServer()
            }
        case "activity.sync":
            enqueue { [weak self] in
                await self?.syncFromServer()
            }
        case "activity.suspend":
            enqueue { [weak self] in
                await self?.markStale()
            }
        default:
            break
        }
    }

    /// Ends islands this process started, drops in-memory credentials, and
    /// removes this app's pending activity notifications.
    func reset() {
        generation += 1
        chain?.cancel()
        chain = nil
        credentials = nil
        known.removeAll()
        notificationIds.removeAll()
        let live = activities
        activities.removeAll()
        for activity in live.values {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        clearNotifications()
    }

    /// Deep link from a notification tap, a Live Activity tap, or the shell.
    /// Emits `session.open` with `serverId` and `sessionId` (and `turnId`
    /// when the link has one). Invalid links emit nothing.
    func open(_ url: URL) {
        guard let target = CodegActivityLink.parse(url) else { return }
        var payload: [String: Any] = [
            "serverId": target.serverId,
            "sessionId": target.sessionId,
        ]
        if let turnId = target.turnId {
            payload["turnId"] = turnId
        }
        emit("session.open", UUID().uuidString, payload)
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = chain
        let captured = generation
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == captured, !Task.isCancelled else { return }
            await operation()
        }
        chain = next
    }

    private func observeLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.enqueue { await self?.markStale() }
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.enqueue { await self?.syncFromServer() }
            }
        })
    }

    private func adoptExisting() {
        for activity in Activity<CodegActivityAttributes>.activities {
            let key = Self.activityKey(
                serverId: activity.attributes.serverId,
                sessionId: activity.attributes.sessionId
            )
            activities[key] = activity
            let state = activity.content.state
            known[key] = KnownActivity(
                turnId: state.turnId,
                state: state.activityState,
                updatedAt: Int64(state.updatedAt)
            )
        }
    }

    private func apply(_ update: ActivityUpdate, source: UpdateSource) async {
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        if let previous = known[key], update.updatedAt < previous.updatedAt {
            return
        }
        let previous = known[key]
        let changed = previous?.turnId != update.turnId || previous?.state != update.state
        known[key] = KnownActivity(
            turnId: update.turnId,
            state: update.state,
            updatedAt: update.updatedAt
        )
        let content = Self.content(for: update, staleDate: Self.freshStaleDate(update.updatedAt))
        let gen = generation
        if CodegActivityState.isTerminal(update.state) {
            if let activity = activities.removeValue(forKey: key) {
                await activity.update(content)
                await activity.end(
                    content,
                    dismissalPolicy: .after(Date().addingTimeInterval(300))
                )
            }
        } else if let activity = activities[key] {
            await activity.update(content)
            guard generation == gen else { return }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = CodegActivityAttributes(
                sessionId: update.sessionId,
                serverId: update.serverId
            )
            // Local start only. No pushType, so ActivityKit mints no token.
            if let activity = try? Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            ) {
                guard generation == gen else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                    return
                }
                activities[key] = activity
            }
        }
        guard generation == gen, changed, shouldAnnounce(source, previous: previous, update: update) else {
            return
        }
        await notify(update)
    }

    private func shouldAnnounce(
        _ source: UpdateSource,
        previous: KnownActivity?,
        update: ActivityUpdate
    ) -> Bool {
        if source == .live { return true }
        if previous == nil { return update.state == CodegActivityState.waiting }
        if previous?.state == update.state { return false }
        return update.state == CodegActivityState.waiting
            || CodegActivityState.isTerminal(update.state)
    }

    private func markStale() async {
        let now = Date()
        for activity in activities.values {
            let state = activity.content.state
            await activity.update(ActivityContent(state: state, staleDate: now))
        }
    }

    private func syncFromServer() async {
        guard let credentials, !syncing else { return }
        guard let url = Self.activitiesURL(base: credentials.baseURL) else { return }
        syncing = true
        defer { syncing = false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let gen = generation
        guard
            let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse,
            http.statusCode == 200,
            generation == gen
        else { return }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return
        }
        let serverKey = Self.serverKey(credentials.serverId)
        var seen = Set<String>()
        for row in rows {
            guard var payload = row as? [String: Any] else { continue }
            payload["serverId"] = credentials.serverId
            guard let update = ActivityUpdate(payload: payload) else { continue }
            let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
            seen.insert(key)
            await apply(update, source: .reconcile)
            guard generation == gen else { return }
        }
        let staleKeys = activities.keys.filter { key in
            key.hasPrefix(serverKey + "|") && !seen.contains(key)
        }
        for key in staleKeys {
            guard generation == gen else { return }
            await endMissing(key)
        }
    }

    private func endMissing(_ key: String) async {
        known[key] = nil
        guard let activity = activities.removeValue(forKey: key) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    private func notify(_ update: ActivityUpdate) async {
        guard let link = CodegActivityLink.url(
            sessionId: update.sessionId,
            serverId: update.serverId,
            turnId: update.turnId
        ) else { return }
        guard await notificationAllowed() else { return }
        let center = UNUserNotificationCenter.current()
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        if let previous = notificationIds[key] {
            center.removePendingNotificationRequests(withIdentifiers: [previous])
            center.removeDeliveredNotifications(withIdentifiers: [previous])
        }
        let identifier = "codeg.activity.\(UUID().uuidString)"
        notificationIds[key] = identifier
        let content = UNMutableNotificationContent()
        content.title = "Codeg"
        content.body = CodegActivityState.title(for: update.state)
        content.sound = .default
        content.threadIdentifier = update.serverId
        content.userInfo = [
            "url": link.absoluteString,
            "serverId": update.serverId,
            "sessionId": update.sessionId,
            "turnId": update.turnId,
        ]
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    private func notificationAllowed() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            guard !askedNotificationAuth else { return false }
            askedNotificationAuth = true
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        @unknown default:
            return false
        }
    }

    private func clearNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("codeg.activity.") }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix("codeg.activity.") }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    private func claimNotificationDelegateIfVacant() {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = relay
        }
    }

    nonisolated private static func content(
        for update: ActivityUpdate,
        staleDate: Date?
    ) -> ActivityContent<CodegActivityAttributes.ContentState> {
        ActivityContent(
            state: CodegActivityAttributes.ContentState(
                turnId: update.turnId,
                activityState: update.state,
                updatedAt: Double(update.updatedAt)
            ),
            staleDate: staleDate
        )
    }

    nonisolated private static func freshStaleDate(_ updatedAt: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(updatedAt) / 1000)
            .addingTimeInterval(15 * 60)
    }

    nonisolated static func serverKey(_ serverId: String) -> String {
        UUID(uuidString: serverId)?.uuidString.lowercased() ?? serverId.lowercased()
    }

    nonisolated static func activityKey(serverId: String, sessionId: String) -> String {
        serverKey(serverId) + "|" + sessionId
    }

    nonisolated static func activitiesURL(base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.user == nil, components.password == nil else { return nil }
        let scheme = components.scheme?.lowercased()
        guard scheme == "https" || scheme == "http", components.host != nil else { return nil }
        var path = components.path
        if path.hasSuffix("/") { path.removeLast() }
        components.path = path + "/api/ios/activities"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

private struct KnownActivity {
    var turnId: String
    var state: String
    var updatedAt: Int64
}

private enum UpdateSource {
    case live
    case reconcile
}

private struct ActivityUpdate {
    var serverId: String
    var sessionId: String
    var turnId: String
    var state: String
    var updatedAt: Int64

    init?(payload: [String: Any]) {
        guard
            let serverId = payload["serverId"] as? String,
            UUID(uuidString: serverId) != nil,
            let sessionId = payload["sessionId"] as? String,
            CodegActivityLink.isSessionToken(sessionId),
            let turnId = payload["turnId"] as? String,
            CodegActivityLink.isSessionToken(turnId),
            let state = payload["state"] as? String,
            CodegActivityState.all.contains(state),
            let updatedAt = Self.millis(payload["updatedAt"]),
            updatedAt > 0
        else { return nil }
        self.serverId = serverId
        self.sessionId = sessionId
        self.turnId = turnId
        self.state = state
        self.updatedAt = updatedAt
    }

    private static func millis(_ value: Any?) -> Int64? {
        if value is NSNull { return nil }
        if let number = value as? NSNumber {
            let millis = number.doubleValue
            guard millis.isFinite else { return nil }
            return Int64(millis)
        }
        return nil
    }
}

private struct ServerCredentials {
    var baseURL: URL
    var token: String
    var serverId: String

    init?(payload: [String: Any]) {
        let rawBase = (payload["baseURL"] as? String) ?? (payload["baseUrl"] as? String)
        guard
            let rawBase,
            let baseURL = URL(string: rawBase),
            ActivityCoordinator.activitiesURL(base: baseURL) != nil,
            let token = payload["token"] as? String
        else { return nil }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline), trimmed.count <= 4096 else {
            return nil
        }
        guard
            let serverId = payload["serverId"] as? String,
            UUID(uuidString: serverId) != nil
        else { return nil }
        self.baseURL = baseURL
        self.token = trimmed
        self.serverId = serverId
    }
}

private final class ActivityNotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (@MainActor (URL) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard
            let raw = response.notification.request.content.userInfo["url"] as? String,
            let url = URL(string: raw)
        else { return }
        await MainActor.run {
            onOpen?(url)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        _ = center
        _ = notification
        return [.banner, .sound]
    }
}
