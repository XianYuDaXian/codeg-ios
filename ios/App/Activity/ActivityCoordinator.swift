import ActivityKit
import OSLog
import Foundation
import UIKit
import UserNotifications
import WidgetKit

/// Pure routing decision for foreground in-app banners vs background system notifications.
enum ActivityNotificationRoute: Equatable {
    case none
    case inAppBanner
    case systemNotification
}

enum ActivityNotificationRouter {
    static func route(
        state: String,
        isAppForeground: Bool,
        isDeviceLocked: Bool,
        liveActivityEnabled: Bool,
        deliveredViaLiveActivity: Bool
    ) -> ActivityNotificationRoute {
        let isWaiting = state == CodegActivityState.waiting
        let isTerminal = CodegActivityState.isTerminal(state)
        guard isWaiting || isTerminal else { return .none }
        if isAppForeground && !isDeviceLocked {
            // The caller suppresses banners for the visible server/session pair.
            return .inAppBanner
        }
        return liveActivityEnabled ? .none : .systemNotification
    }
}

/// Deduplicates notification events across live updates, late prompt suggestions, and server reconciles.
struct ActivityNotificationDeduplicator {
    private var announcedKeys: Set<String> = []
    private var announcedOrder: [String] = []
    private var lastAnnouncedStateBySession: [String: (state: String, pendingRequestId: String?)] = [:]
    private let maxHistory = 128

    mutating func shouldAnnounce(
        sessionKey: String,
        turnId: String,
        state: String,
        pendingRequestId: String?,
        isReconcile: Bool,
        hadPreviousKnown: Bool,
        previousTurnId: String?,
        previousState: String?,
        previousPendingRequestId: String?
    ) -> Bool {
        guard state == CodegActivityState.waiting || CodegActivityState.isTerminal(state) else {
            return false
        }
        let normalizedReq = pendingRequestId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let eventKey = "\(sessionKey)|\(turnId)|\(state)|\(normalizedReq)"
        if announcedKeys.contains(eventKey) {
            return false
        }

        if isReconcile {
            if !hadPreviousKnown {
                // Cold-start / first reconcile: only alert if actively waiting for user action.
                guard state == CodegActivityState.waiting else { return false }
            } else if previousState == state && (previousPendingRequestId ?? "") == normalizedReq {
                return false
            }
            if let last = lastAnnouncedStateBySession[sessionKey],
               last.state == state,
               (last.pendingRequestId ?? "") == normalizedReq {
                return false
            }
        } else {
            let changed = previousTurnId != turnId
                || previousState != state
                || (previousPendingRequestId ?? "") != normalizedReq
            guard changed else { return false }
        }

        announcedKeys.insert(eventKey)
        announcedOrder.append(eventKey)
        if announcedOrder.count > maxHistory {
            let evicted = announcedOrder.removeFirst()
            announcedKeys.remove(evicted)
        }
        lastAnnouncedStateBySession[sessionKey] = (state, normalizedReq.isEmpty ? nil : normalizedReq)
        return true
    }

    mutating func noteRunning(sessionKey: String, newTurn: Bool = false) {
        lastAnnouncedStateBySession.removeValue(forKey: sessionKey)
        // A reopened ChatSession starts its local turn numbering from one again.
        if newTurn {
            let prefix = sessionKey + "|"
            announcedOrder.removeAll { $0.hasPrefix(prefix) }
            announcedKeys = Set(announcedOrder)
        }
    }

    mutating func reset() {
        announcedKeys.removeAll()
        announcedOrder.removeAll()
        lastAnnouncedStateBySession.removeAll()
    }
}

struct RemoteActivityEntry: Equatable {
    let sessionId: String
    let conversationId: Int?
    let connectionId: String?
    let state: String
}

struct LiveActivitySnapshot: Identifiable, Equatable {
    let key: String
    let serverId: UUID
    let serverName: String
    let sessionId: String
    let conversationId: Int?
    let sessionTitle: String
    let state: CodegActivityAttributes.ContentState
    let relevanceScore: Double

    var id: String { key }
    var isWaiting: Bool { state.activityState == CodegActivityState.waiting }
    var isRunning: Bool { state.activityState == CodegActivityState.running }
}

/// Local Live Activities and local notifications for Codeg.
///
/// Works in real time in the background when paired with `BackgroundKeepAlive`,
/// optionally displays Dynamic Island / Live Activity when enabled by the user (default OFF),
/// and routes foreground in-app banners + background system notifications without duplicates.
@MainActor
final class ActivityCoordinator {
    static let liveActivityEnabledKey = "codeg.ios.liveActivityEnabled"

    private let defaults: UserDefaults
    private let emit: NativeEmit
    private let relay = ActivityNotificationRelay.shared
    private let session: URLSession
    private let presentation: @MainActor () -> (active: Bool, unlocked: Bool)
    private var deliveries: [String: ActivityDelivery] = [:]
    private var submitted: [String: CodegActivityAttributes.ContentState] = [:]
    private var activities: [String: Activity<CodegActivityAttributes>] = [:]
    private var known: [String: KnownActivity] = [:]
    private var deduplicator = ActivityNotificationDeduplicator()
    private var notificationIds: [String: String] = [:]
    private var servers: [String: ServerCredentials] = [:]
    private var inventory: [String: Set<String>] = [:]
    private var polling: Task<Void, Never>?
    private var requests: [String: Task<Void, Never>] = [:]
    var onInventory: ((UUID, [RemoteActivityEntry]) -> Void)?
    var onOverviewEnd: ((LiveActivitySnapshot) -> Void)?
    var onSnapshotsChanged: (([LiveActivitySnapshot]) -> Void)?
    var onBecomeActive: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var chains: [String: Task<Void, Never>] = [:]
    private var chainTokens: [String: UInt64] = [:]
    private var lastLocalUpdatedAt: [String: Int64] = [:]
    private var liveSnapshots: [String: LiveActivitySnapshot] = [:]
    private var generation = 0
    private var askedNotificationAuth = false
    private let activityLog = Logger(subsystem: "app.codeg.mobile", category: "LiveActivity")
    private var lastSummaryPushAt: [String: TimeInterval] = [:]
    private var lastPhase: [String: ActivityRefreshPhase] = [:]
    private var pendingSummaries: [String: ActivityUpdate] = [:]
    private var summaryTasks: [String: Task<Void, Never>] = [:]
    private var visibleKey: String?
    private var focus = ActivityFocus()
    private var ranker = ActivityRelevanceRanker()
    private var deferredEndTasks: [String: Task<Void, Never>] = [:]
    private var observation: [String: Task<Void, Never>] = [:]
    private var isDeviceLocked = false

    /// Master switch for Live Activity / Dynamic Island (persisted; defaults to OFF).
    var isLiveActivityEnabled: Bool {
        didSet {
            defaults.set(isLiveActivityEnabled, forKey: Self.liveActivityEnabledKey)
            guard isLiveActivityEnabled != oldValue else { return }
            ClientLog.shared.record("activity", "liveActivityEnabled=\(isLiveActivityEnabled)")
            if !isLiveActivityEnabled {
                disableLiveActivitiesImmediately()
            } else {
                let ids = Array(notificationIds.values)
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
                notificationIds.removeAll()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    var onTurnClock: ((String, String, Int64) -> Void)?
    var onActiveCountChanged: ((Int) -> Void)?
    var onForegroundBanner: ((_ serverId: String, _ sessionId: String, _ title: String, _ subtitle: String, _ isError: Bool, _ isWaiting: Bool) -> Void)?

    func retainChat(serverId: UUID, id: Int) {
        focus.retain(Self.activityKey(serverId: serverId.uuidString, sessionId: String(id)))
    }

    func releaseChat(serverId: UUID, id: Int, end: Bool) {
        let key = Self.activityKey(serverId: serverId.uuidString, sessionId: String(id))
        focus.release(key)
        if end && !isDiscovered(key) { retire(key); notifyActiveCount() }
    }

    func selectActivity(serverId: UUID, sessionId: String?) {
        let target = sessionId.map { Self.activityKey(serverId: serverId.uuidString, sessionId: $0) }
        guard focus.select(target) else { return }
        for key in Array(activities.keys) where !focus.accepts(key) {
            if deferredEndTasks[key] == nil && !isDiscovered(key) { retire(key) }
        }
        notifyActiveCount()
    }

    private func retire(_ key: String) {
        chains.removeValue(forKey: key)?.cancel()
        chainTokens[key] = nil
        observation.removeValue(forKey: key)?.cancel()
        deferredEndTasks.removeValue(forKey: key)?.cancel()
        summaryTasks.removeValue(forKey: key)?.cancel()
        pendingSummaries[key] = nil
        lastSummaryPushAt[key] = nil
        lastPhase[key] = nil
        deliveries.removeValue(forKey: key)?.cancel()
        submitted[key] = nil
        ranker.remove(key)
        if liveSnapshots.removeValue(forKey: key) != nil {
            publishSnapshots()
        }
        if let old = activities.removeValue(forKey: key) {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func setVisibleSessionId(_ sessionId: String?, serverId: UUID? = nil) {
        visibleKey = serverId.flatMap { id in sessionId.map { Self.activityKey(serverId: id.uuidString, sessionId: $0) } }
    }

    private func isDiscovered(_ key: String) -> Bool {
        inventory.values.contains { $0.contains(key) }
    }

    init(emit: @escaping NativeEmit, session: URLSession? = nil, defaults: UserDefaults = .standard,
         presentation: @escaping @MainActor () -> (active: Bool, unlocked: Bool) = {
             (UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable)
         }) {
        self.presentation = presentation
        self.defaults = defaults
        self.emit = emit
        if defaults.object(forKey: Self.liveActivityEnabledKey) == nil {
            self.isLiveActivityEnabled = false
        } else {
            self.isLiveActivityEnabled = defaults.bool(forKey: Self.liveActivityEnabledKey)
        }
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
        if isLiveActivityEnabled {
            WidgetCenter.shared.reloadAllTimelines()
        }
        relay.onOpen = { [weak self] url in
            self?.open(url)
        }
        claimNotificationDelegateIfVacant()
        adoptExisting()
        observeLifecycle()
    }

    func disableLiveActivitiesImmediately() {
        IslandLab.shared.stop("灵动岛总开关已关闭")
        for task in deferredEndTasks.values { task.cancel() }
        deferredEndTasks.removeAll()
        for task in observation.values { task.cancel() }
        observation.removeAll()
        for delivery in deliveries.values { delivery.cancel() }
        deliveries.removeAll()
        submitted.removeAll()
        ranker.clearEntries()
        let tracked = activities
        activities.removeAll()
        onActiveCountChanged?(0)
        for activity in tracked.values {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        for systemActivity in Activity<CodegActivityAttributes>.activities {
            Task { await systemActivity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Requests system notification permission proactively while in foreground so background alerts work.
    func requestNotificationAuthorizationIfNeeded() async {
        guard !isLiveActivityEnabled else { return }
        claimNotificationDelegateIfVacant()
        guard UIApplication.shared.applicationState == .active else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined, !askedNotificationAuth else { return }
        askedNotificationAuth = true
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func activeStartedAtMs(serverId: String, sessionId: String) -> Int64? {
        let key = Self.activityKey(serverId: serverId, sessionId: sessionId)
        if let active = activities[key],
           !CodegActivityState.isTerminal(active.content.state.activityState) {
            let s = Int64(active.content.state.startedAt)
            if s > 0 { return s }
        }
        if let k = known[key], !CodegActivityState.isTerminal(k.state), k.startedAt > 0 {
            return k.startedAt
        }
        return nil
    }

    func handle(_ type: String, id: String, payload: [String: Any]) {
        _ = id
        claimNotificationDelegateIfVacant()
        switch type {
        case "activity.update":
            guard let update = ActivityUpdate(payload: payload) else { return }
            submitLive(update)
        case "activity.configure":
            configureServers([payload])
        case "activity.sync":
            Task { [weak self] in await self?.syncFromServer() }
        case "activity.suspend":
            for key in Array(activities.keys) {
                enqueue(for: key) { [weak self] in
                    await self?.markStale(key: key)
                }
            }
        default:
            break
        }
    }

    var hasPendingUpdates: Bool { !chains.isEmpty }

    func flushPendingUpdates() async {
        while !chains.isEmpty {
            let pending = Array(chains.values)
            for task in pending {
                await task.value
            }
        }
    }

    func reset() {
        generation += 1
        for task in chains.values { task.cancel() }
        chains.removeAll()
        chainTokens.removeAll()
        lastLocalUpdatedAt.removeAll()
        polling?.cancel()
        polling = nil
        for task in requests.values { task.cancel() }
        requests.removeAll()
        servers.removeAll()
        inventory.removeAll()
        visibleKey = nil
        known.removeAll()
        liveSnapshots.removeAll()
        deduplicator.reset()
        focus = ActivityFocus()
        ranker.reset()
        notificationIds.removeAll()
        lastSummaryPushAt.removeAll()
        lastPhase.removeAll()
        for task in summaryTasks.values { task.cancel() }
        summaryTasks.removeAll()
        pendingSummaries.removeAll()
        for task in observation.values { task.cancel() }
        observation.removeAll()
        for delivery in deliveries.values { delivery.cancel() }
        deliveries.removeAll()
        submitted.removeAll()
        for task in deferredEndTasks.values { task.cancel() }
        deferredEndTasks.removeAll()
        let live = activities
        activities.removeAll()
        onActiveCountChanged?(0)
        publishSnapshots()
        for activity in live.values {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        clearNotifications()
    }

    func setNotificationRoutingReady(_ ready: Bool) {
        relay.setReady(ready)
    }

    func open(_ url: URL) {
        guard let target = CodegActivityLink.parse(url) else { return }
        var payload: [String: Any] = [
            "serverId": target.serverId,
            "sessionId": target.sessionId,
        ]
        if let turnId = target.turnId {
            payload["turnId"] = turnId
        }
        if let action = target.action {
            payload["action"] = action
        }
        emit("session.open", UUID().uuidString, payload)
    }

    /// Coalesce text before the serial ActivityKit queue. A quiet stream still delivers its final chunk.
    private func submitLive(_ update: ActivityUpdate) {
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        let elapsed = ProcessInfo.processInfo.systemUptime - (lastSummaryPushAt[key] ?? 0)
        let delay = update.phase.delay(after: lastPhase[key], elapsed: elapsed, newTurn: update.newTurn)
        if delay > 0 && !update.forceRefresh {
            ClientLog.shared.record("activity", "defer revision=\(update.updatedAt) ms=\(Int(delay * 1000))")
            pendingSummaries[key] = update
            if summaryTasks[key] == nil {
                summaryTasks[key] = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled, let self else { return }
                    self.summaryTasks[key] = nil
                    if let latest = self.pendingSummaries.removeValue(forKey: key) { self.pushLive(latest, key: key) }
                }
            }
            return
        }
        summaryTasks.removeValue(forKey: key)?.cancel()
        pendingSummaries[key] = nil
        pushLive(update, key: key)
    }

    private func pushLive(_ update: ActivityUpdate, key: String) {
        ClientLog.shared.record("activity", "queue state=\(update.state) revision=\(update.updatedAt)")
        lastSummaryPushAt[key] = ProcessInfo.processInfo.systemUptime
        lastPhase[key] = update.phase
        activityLog.info("Queued state=\(update.state, privacy: .public) revision=\(update.updatedAt) command=\(update.commandDescription != nil)")
        let queuedAt = ProcessInfo.processInfo.systemUptime
        enqueue(for: key) { [weak self] in
            ClientLog.shared.record("activity", "apply revision=\(update.updatedAt) queueMs=\(Int((ProcessInfo.processInfo.systemUptime - queuedAt) * 1000))")
            await self?.apply(update, source: .live)
        }
    }

    private func enqueue(for key: String, _ operation: @escaping @MainActor () async -> Void) {
        let previous = chains[key]
        let captured = generation
        let myToken = (chainTokens[key] ?? 0) &+ 1
        chainTokens[key] = myToken
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == captured, !Task.isCancelled else { return }
            await operation()
            if self.chainTokens[key] == myToken {
                self.chains[key] = nil
            }
        }
        chains[key] = next
    }

    private func nextLocalUpdatedAt(for key: String, candidate: Int64? = nil) -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let base = candidate.map { max($0, now) } ?? now
        let prev = lastLocalUpdatedAt[key] ?? 0
        let next = max(base, prev + 1)
        lastLocalUpdatedAt[key] = next
        return next
    }

    private func publishSnapshots() {
        let ordered = liveSnapshots.values
            .filter { !CodegActivityState.isTerminal($0.state.activityState) }
            .sorted { lhs, rhs in
                if lhs.isWaiting != rhs.isWaiting { return lhs.isWaiting }
                if lhs.relevanceScore != rhs.relevanceScore { return lhs.relevanceScore > rhs.relevanceScore }
                if lhs.state.startedAt != rhs.state.startedAt { return lhs.state.startedAt > rhs.state.startedAt }
                return lhs.key < rhs.key
            }
        onSnapshotsChanged?(ordered)
    }

    private func bindActivity(_ activity: Activity<CodegActivityAttributes>, key: String,
                              state: CodegActivityAttributes.ContentState) {
        observation.removeValue(forKey: key)?.cancel()
        deliveries.removeValue(forKey: key)?.cancel()
        activities[key] = activity
        deliveries[key] = ActivityDelivery(activity, category: "activity")
        submitted[key] = state
        observation[key] = Task { @MainActor [weak self] in
            for await observed in activity.contentUpdates {
                guard !Task.isCancelled else { break }
                ClientLog.shared.record("activity", "contentUpdates revision=\(Int64(observed.state.updatedAt)) state=\(observed.state.activityState)")
                await self?.deliveries[key]?.observeConfirmed(observed)
            }
        }
    }

    // iOS exposes dismissal but not a user's temporary swipe to hide the Island.
    // Refresh the most relevant live frame while a local request is still permitted.
    private func restoreLiveActivities(leaving: Bool) {
        guard isLiveActivityEnabled, !isDeviceLocked, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let snapshots = liveSnapshots.values.filter {
            !CodegActivityState.isTerminal(known[$0.key]?.state ?? $0.state.activityState) &&
            (focus.accepts($0.key) || isDiscovered($0.key))
        }
        let preferred = snapshots.max { lhs, rhs in
            if lhs.isWaiting != rhs.isWaiting { return rhs.isWaiting }
            if (lhs.key == visibleKey) != (rhs.key == visibleKey) { return rhs.key == visibleKey }
            return lhs.relevanceScore < rhs.relevanceScore
        }
        let current = Activity<CodegActivityAttributes>.activities
        for snapshot in snapshots {
            let key = snapshot.key
            let active = current.first {
                Self.activityKey(serverId: $0.attributes.serverId, sessionId: $0.attributes.sessionId) == key &&
                $0.activityState != .dismissed && $0.activityState != .ended
            }
            let existing = active ?? activities[key]
            if let existing, existing.activityState != .dismissed, existing.activityState != .ended {
                if existing.id != activities[key]?.id { bindActivity(existing, key: key, state: snapshot.state) }
                guard leaving, preferred?.key == key else { continue }
                enqueue(for: key) { [weak self] in
                    guard let self, self.isLiveActivityEnabled, self.activities[key]?.id == existing.id,
                          let latest = self.liveSnapshots[key], !CodegActivityState.isTerminal(latest.state.activityState) else { return }
                    var state = latest.state
                    state.updatedAt = Double(self.nextLocalUpdatedAt(for: key))
                    self.submitted[key] = state
                    let frame = ActivityContent(state: state, staleDate: Self.freshStaleDate(Int64(state.updatedAt)),
                                                relevanceScore: latest.relevanceScore + 1)
                    await self.deliveries[key]?.submit(frame, alert: nil)
                }
            } else if UIApplication.shared.applicationState != .background {
                let attributes = CodegActivityAttributes(sessionId: snapshot.sessionId, serverId: snapshot.serverId.uuidString)
                let frame = ActivityContent(state: snapshot.state, staleDate: Self.freshStaleDate(Int64(snapshot.state.updatedAt)),
                                            relevanceScore: snapshot.relevanceScore)
                do {
                    let activity = try Activity.request(attributes: attributes, content: frame, pushType: nil)
                    bindActivity(activity, key: key, state: snapshot.state)
                } catch {
                    ClientLog.shared.record("activity", "restore failed code=\((error as NSError).code)")
                }
            }
        }
        notifyActiveCount()
    }

    private func observeLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreLiveActivities(leaving: true) }
        })
        // Note: Do NOT immediately markStale() on didEnterBackgroundNotification!
        // With BackgroundKeepAlive active, WebSocket updates continue updating Dynamic Island live.
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isDeviceLocked = false
                guard let self else { return }
                if self.isLiveActivityEnabled {
                    for key in Array(self.deliveries.keys) {
                        self.enqueue(for: key) { [weak self] in
                            guard let self, self.isLiveActivityEnabled else { return }
                            await self.deliveries[key]?.resume()
                        }
                    }
                }
                self.onBecomeActive?()
                await IslandLab.shared.resumeDelivery()
                await self.syncFromServer()
                self.restoreLiveActivities(leaving: false)
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isDeviceLocked = true
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isDeviceLocked = false
            }
        })
    }

    private func adoptExisting() {
        // End activities created by the previous widget schema. The current session
        // will recreate one with the mapped desktop agent icon on its next update.
        for activity in Activity<CodegActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func apply(_ update: ActivityUpdate, source: UpdateSource) async {
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        let previous = known[key]
        let isWaitingOrTerminal = update.state == CodegActivityState.waiting || CodegActivityState.isTerminal(update.state)
        if !focus.accepts(key), !isDiscovered(key), !isWaitingOrTerminal {
            ClientLog.shared.record("activity", "skip unfocused")
            return
        }
        if let active = activities[key], active.activityState == .dismissed || active.activityState == .ended {
            observation.removeValue(forKey: key)?.cancel()
            activities[key] = nil
            deliveries.removeValue(forKey: key)?.cancel()
            submitted[key] = nil
            ranker.remove(key)
            ClientLog.shared.record("activity", "detached expired instance")
        }
        if source == .reconcile, let previous {
            if let prevServerUpdated = previous.serverUpdatedAt, update.updatedAt < prevServerUpdated {
                return
            }
            if previous.state == update.state && previous.serverTurnId == update.turnId &&
                (activities[key] != nil || !isLiveActivityEnabled || CodegActivityState.isTerminal(update.state)) &&
                (CodegActivityState.isTerminal(update.state) || liveSnapshots[key] != nil) {
                return
            }
        }
        if update.state == CodegActivityState.running {
            deduplicator.noteRunning(sessionKey: key, newTurn: update.newTurn)
        }
        let stateChanged = previous?.turnId != update.turnId
            || previous?.state != update.state
            || previous?.pendingRequestId != update.pendingRequestId
        // ActivityKit's observed state may still be one or more updates behind the stream.
        let current = submitted[key] ?? activities[key]?.content.state ?? liveSnapshots[key]?.state
        if source == .live, !stateChanged, !update.forceRefresh, !update.newTurn,
           current?.phaseLabel == update.phaseLabel, current?.summaryText == update.summaryText,
           current?.detail == update.detail,
           current?.commandDescription == update.commandDescription, current?.sessionTitle == update.sessionTitle {
            return
        }

        let serverName = servers[Self.serverKey(update.serverId)]?.name ?? ""
        let rawIncomingTitle = update.sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedIncoming: String = {
            if !serverName.isEmpty, rawIncomingTitle.hasPrefix(serverName + " · ") {
                return String(rawIncomingTitle.dropFirst((serverName + " · ").count))
            }
            return rawIncomingTitle
        }()
        let cleanTitle = strippedIncoming.isEmpty ? (previous?.cleanTitle.isEmpty == false ? previous!.cleanTitle : "Codeg") : strippedIncoming
        var resolvedTitle = cleanTitle
        let resolvedAgent = update.agentName.isEmpty ? (previous?.agentName ?? "") : update.agentName
        let resolvedConnId = (update.connectionId?.isEmpty == false) ? update.connectionId : previous?.connectionId

        if servers.count > 1 && !serverName.isEmpty && !resolvedTitle.hasPrefix(serverName + " · ") {
            resolvedTitle = serverName + " · " + resolvedTitle
        }

        let localUpdatedAt = nextLocalUpdatedAt(for: key, candidate: source == .live ? update.updatedAt : nil)
        let activeStart = previous.flatMap { CodegActivityState.isTerminal($0.state) ? nil : $0.startedAt }
        let changedServerTurn = source == .reconcile && previous?.serverTurnId != nil
            && previous?.serverTurnId != update.turnId
            && (previous?.serverUpdatedAt == nil || update.startedAt >= (previous?.serverUpdatedAt ?? 0))
        let normalizedIncomingStart: Int64 = {
            if source == .reconcile, update.startedAt > 0, update.updatedAt >= update.startedAt {
                let elapsedMs = min(12 * 3600 * 1000, max(0, update.updatedAt - update.startedAt))
                return localUpdatedAt - elapsedMs
            }
            return update.startedAt
        }()
        let resolvedStartedAt = TurnClock.resolve(previous: activeStart, incoming: normalizedIncomingStart,
                                                 now: localUpdatedAt, newTurn: update.newTurn || changedServerTurn)
        if !CodegActivityState.isTerminal(update.state) {
            onTurnClock?(update.serverId, update.sessionId, resolvedStartedAt)
        }

        var enriched = update
        // The server activity index carries timestamps and status only.
        if source == .reconcile, let current, !changedServerTurn, current.activityState == update.state,
           update.pendingRequestId == nil || update.pendingRequestId == current.pendingRequestId {
            enriched.turnId = current.turnId
            enriched.detail = current.detail
            enriched.agentType = current.agentType
            enriched.summaryText = current.summaryText
            enriched.phaseLabel = current.phaseLabel
            enriched.commandDescription = current.commandDescription
            enriched.promptSuggestion = current.promptSuggestion
            enriched.pendingActionTitle = current.pendingActionTitle
            enriched.pendingRequestId = current.pendingRequestId
            enriched.pendingAllowOptionId = current.pendingAllowOptionId
            enriched.pendingDenyOptionId = current.pendingDenyOptionId
        }
        enriched.sessionTitle = resolvedTitle
        enriched.agentName = resolvedAgent
        enriched.connectionId = resolvedConnId
        enriched.startedAt = resolvedStartedAt
        enriched.updatedAt = localUpdatedAt

        known[key] = KnownActivity(
            turnId: enriched.turnId,
            state: enriched.state,
            startedAt: resolvedStartedAt,
            updatedAt: localUpdatedAt,
            serverUpdatedAt: source == .reconcile ? update.updatedAt : previous?.serverUpdatedAt,
            sessionTitle: resolvedTitle,
            cleanTitle: cleanTitle,
            agentName: resolvedAgent,
            connectionId: resolvedConnId,
            serverTurnId: source == .reconcile ? update.turnId : (update.newTurn ? nil : previous?.serverTurnId),
            pendingRequestId: enriched.pendingRequestId
        )

        let contentState = Self.contentState(for: enriched)
        let relevanceScore = ranker.score(
            for: key,
            state: contentState,
            newTurn: enriched.newTurn || changedServerTurn
        )
        if CodegActivityState.isTerminal(enriched.state) {
            if let prior = liveSnapshots[key] { onOverviewEnd?(prior.replacing(state: contentState)) }
            if liveSnapshots.removeValue(forKey: key) != nil {
                publishSnapshots()
            }
        } else if let serverUUID = UUID(uuidString: enriched.serverId) {
            let nextSnapshot = LiveActivitySnapshot(
                key: key,
                serverId: serverUUID,
                serverName: serverName,
                sessionId: enriched.sessionId,
                conversationId: Int(enriched.sessionId),
                sessionTitle: cleanTitle,
                state: contentState,
                relevanceScore: relevanceScore
            )
            if liveSnapshots[key] != nextSnapshot {
                liveSnapshots[key] = nextSnapshot
                publishSnapshots()
            }
        }
        let content = ActivityContent(
            state: contentState,
            staleDate: Self.freshStaleDate(enriched.updatedAt),
            relevanceScore: relevanceScore
        )
        let gen = generation
        let environment = presentation()
        let locked = isDeviceLocked || !environment.unlocked
        let isAppForeground = environment.active && !locked
        let wantsAlert = deduplicator.shouldAnnounce(
            sessionKey: key,
            turnId: enriched.turnId,
            state: enriched.state,
            pendingRequestId: enriched.pendingRequestId,
            isReconcile: source == .reconcile,
            hadPreviousKnown: previous != nil,
            previousTurnId: previous?.turnId,
            previousState: previous?.state,
            previousPendingRequestId: previous?.pendingRequestId
        )

        // Cancel any pending terminal auto-dismiss if the same session resumes running
        if !CodegActivityState.isTerminal(enriched.state) {
            deferredEndTasks.removeValue(forKey: key)?.cancel()
        }

        var deliveredViaLiveActivity = false
        if isLiveActivityEnabled {
            let finalAnswer = source == .live && (focus.accepts(key) || activities[key] != nil) &&
                ActivityPreview.shouldAlertFinal(content.state, current: current)
            // The foreground banner and the activity have separate delivery histories.
            let needsAction = ActivityPreview.shouldAlertInteraction(state: enriched.state,
                request: enriched.pendingRequestId, current: current)
            if enriched.state == CodegActivityState.waiting {
                ClientLog.shared.record("activity", "interaction revision=\(enriched.updatedAt) alert=\(needsAction) actions=\(content.state.actions.count) foreground=\(isAppForeground) locked=\(locked) existing=\(activities[key] != nil)")
            }
            let alertConfig = finalAnswer || needsAction ? Self.alertConfiguration(for: enriched, locked: locked) : nil

            if CodegActivityState.isTerminal(enriched.state) {
                ClientLog.shared.record("activity", "terminal revision=\(enriched.updatedAt) alert=\(finalAnswer) existing=\(activities[key] != nil)")
                if let delivery = deliveries[key] {
                    submitted[key] = content.state
                    await delivery.submit(content, alert: alertConfig)
                    guard generation == gen, deliveries[key] === delivery else { return }
                    deliveredViaLiveActivity = true
                    deferredEndTasks[key]?.cancel()
                    deferredEndTasks[key] = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 300_000_000_000)
                        guard !Task.isCancelled, let self, self.generation == gen else { return }
                        guard let current = self.activities[key],
                              CodegActivityState.isTerminal(self.submitted[key]?.activityState ?? current.content.state.activityState) else { return }
                        self.deliveries.removeValue(forKey: key)?.cancel()
                        self.submitted[key] = nil
                        self.ranker.remove(key)
                        self.activities.removeValue(forKey: key)
                        self.observation.removeValue(forKey: key)?.cancel()
                        await current.end(current.content, dismissalPolicy: .immediate)
                    }
                }
            } else if let delivery = deliveries[key] {
                submitted[key] = content.state
                await delivery.submit(content, alert: alertConfig)
                deliveredViaLiveActivity = true
                guard generation == gen else { return }
            } else if (focus.accepts(key) || isDiscovered(key) || (needsAction && source == .live)), ActivityAuthorizationInfo().areActivitiesEnabled {
                let attributes = CodegActivityAttributes(
                    sessionId: enriched.sessionId,
                    serverId: enriched.serverId
                )
                do {
                    let activity = try Activity.request(
                        attributes: attributes,
                        content: content,
                        pushType: nil
                    )
                    guard generation == gen else {
                        await activity.end(nil, dismissalPolicy: .immediate)
                        return
                    }
                    bindActivity(activity, key: key, state: content.state)
                    deliveredViaLiveActivity = true
                    if let alertConfig {
                        await activity.update(content, alertConfiguration: alertConfig)
                    }
                } catch {
                    ClientLog.shared.record("activity", "request failed code=\((error as NSError).code)")
                }
            }
        } else if let stale = activities.removeValue(forKey: key) {
            deliveries.removeValue(forKey: key)?.cancel()
            submitted[key] = nil
            ranker.remove(key)
            observation.removeValue(forKey: key)?.cancel()
            deferredEndTasks.removeValue(forKey: key)?.cancel()
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }

        defer {
            if generation == gen {
                notifyActiveCount()
            }
        }
        if isWaitingOrTerminal {
            ClientLog.shared.record("activity", "route state=\(enriched.state) announce=\(wantsAlert) visible=\(key == visibleKey) active=\(isAppForeground) locked=\(locked)")
        }
        guard generation == gen, wantsAlert else {
            return
        }
        let route = ActivityNotificationRouter.route(
            state: enriched.state,
            isAppForeground: isAppForeground,
            isDeviceLocked: locked,
            liveActivityEnabled: isLiveActivityEnabled,
            deliveredViaLiveActivity: deliveredViaLiveActivity
        )
        switch route {
        case .none:
            return
        case .inAppBanner:
            guard key != visibleKey else { return }
            let bannerTitle = enriched.sessionTitle.isEmpty || enriched.sessionTitle == "Codeg"
                ? (enriched.agentName.isEmpty ? "Codeg" : enriched.agentName)
                : enriched.sessionTitle
            let bannerBody = Self.alertBody(for: enriched, maxChars: 90)
            onForegroundBanner?(
                enriched.serverId, enriched.sessionId,
                bannerTitle,
                bannerBody,
                enriched.state == CodegActivityState.failed,
                enriched.state == CodegActivityState.waiting
            )
        case .systemNotification:
            await notify(enriched)
        }
    }

    private static func alertBody(for update: ActivityUpdate, maxChars: Int) -> String {
        if let pending = update.pendingActionTitle, !pending.isEmpty {
            let prefix = update.phaseLabel.isEmpty ? "等待确认" : update.phaseLabel
            return "\(prefix)：\(CodegPlainText.cleanSummary(pending, maxChars: maxChars))"
        }
        let heading = !update.phaseLabel.isEmpty ? update.phaseLabel : CodegActivityState.title(for: update.state)
        if !update.summaryText.isEmpty {
            return "\(heading) · \(CodegPlainText.cleanSummary(update.summaryText, maxChars: maxChars))"
        }
        return heading
    }

    private static func alertConfiguration(for update: ActivityUpdate, locked: Bool) -> AlertConfiguration {
        if locked {
            return AlertConfiguration(title: "Codeg", body: update.state == CodegActivityState.waiting ? "有新的交互请求，请解锁查看" : "回复已完成，请解锁查看", sound: .default)
        }
        let titlePart = update.sessionTitle.isEmpty || update.sessionTitle == "Codeg" ? "" : " · \(update.sessionTitle)"
        let title = "Codeg\(titlePart)"
        let body: String
        if let pending = update.pendingActionTitle, !pending.isEmpty {
            body = "等待确认：\(CodegPlainText.cleanSummary(pending, maxChars: 100))"
        } else if let command = update.commandDescription {
            body = "命令：\(command)"
        } else if !update.summaryText.isEmpty {
            body = "\(CodegActivityState.title(for: update.state))：\(CodegPlainText.cleanSummary(update.summaryText, maxChars: 120))"
        } else {
            body = CodegActivityState.title(for: update.state)
        }
        return AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: title),
            body: LocalizedStringResource(stringLiteral: body),
            sound: .default
        )
    }

    static func isActiveForKeepAlive(submitted: String?, observed: String) -> Bool {
        // ActivityKit may keep reporting an older frame after a rejected background update.
        !CodegActivityState.isTerminal(submitted ?? observed)
    }

    private func notifyActiveCount() {
        let active = activities.filter { key, activity in
            Self.isActiveForKeepAlive(submitted: known[key]?.state, observed: activity.content.state.activityState)
        }.count
        onActiveCountChanged?(active)
    }

    private func markStale(key: String) async {
        guard isLiveActivityEnabled, let activity = activities[key] else { return }
        let state = submitted[key] ?? activity.content.state
        let score = ranker.currentScore(for: key) ?? activity.content.relevanceScore
        await activity.update(ActivityContent(state: state, staleDate: Date(), relevanceScore: score))
    }

    func configureServers(_ payloads: [[String: Any]]) {
        var next: [String: ServerCredentials] = [:]
        for payload in payloads {
            guard let server = ServerCredentials(payload: payload) else { continue }
            next[Self.serverKey(server.serverId)] = server
        }
        for (id, server) in servers where next[id] != server {
            requests.removeValue(forKey: id)?.cancel()
            inventory[id] = nil
            if let uuid = UUID(uuidString: id) { onInventory?(uuid, []) }
            for key in Set(known.keys).union(activities.keys).union(liveSnapshots.keys) where key.hasPrefix(id + "|") {
                known[key] = nil
                retire(key)
            }
        }
        servers = next
        notifyActiveCount()
        polling?.cancel()
        guard !servers.isEmpty else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.syncFromServer()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func syncFromServer() async {
        // Give each server an independent in-flight slot so an offline host cannot block its peers.
        for (id, server) in servers where requests[id] == nil {
            requests[id] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.fetchIndex(server)
                if !Task.isCancelled { self?.requests[id] = nil }
            }
        }
    }

    private func fetchIndex(_ credentials: ServerCredentials) async {
        guard let url = Self.activitiesURL(base: credentials.baseURL) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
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
        guard servers[Self.serverKey(credentials.serverId)] == credentials else { return }
        reconcile(rows: rows, credentials: credentials, gen: gen)
    }

    private func reconcile(rows: [Any], credentials: ServerCredentials, gen: Int) {
        let serverKey = Self.serverKey(credentials.serverId)
        let updates = rows.compactMap { row -> ActivityUpdate? in
            guard var payload = row as? [String: Any] else { return nil }
            payload["serverId"] = credentials.serverId
            guard var update = ActivityUpdate(payload: payload) else { return nil }
            let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
            if update.sessionTitle.isEmpty && known[key] == nil { update.sessionTitle = "会话 " + update.sessionId }
            if update.phaseLabel.isEmpty { update.phaseLabel = CodegActivityState.title(for: update.state) }
            return update
        }
        let live = updates.filter { !CodegActivityState.isTerminal($0.state) }
        let seen = Set(updates.map { Self.activityKey(serverId: $0.serverId, sessionId: $0.sessionId) })
        inventory[serverKey] = Set(live.map { Self.activityKey(serverId: $0.serverId, sessionId: $0.sessionId) })
        if let id = UUID(uuidString: serverKey) {
            let entries = live.map {
                RemoteActivityEntry(
                    sessionId: $0.sessionId,
                    conversationId: Int($0.sessionId),
                    connectionId: $0.connectionId,
                    state: $0.state
                )
            }
            onInventory?(id, entries)
        }
        let orderedUpdates = updates.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
            return lhs.startedAt < rhs.startedAt
        }
        for update in orderedUpdates {
            guard generation == gen, servers[serverKey] == credentials else { return }
            let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
            if CodegActivityState.isTerminal(update.state), known[key] == nil { continue }
            enqueue(for: key) { [weak self] in
                guard let self, self.generation == gen, self.servers[serverKey] == credentials else { return }
                await self.apply(update, source: .reconcile)
            }
        }
        let staleKeys = Set(activities.keys).union(liveSnapshots.keys).filter { key in
            key.hasPrefix(serverKey + "|") && !seen.contains(key)
        }
        for key in staleKeys {
            guard generation == gen else { return }
            // The server publishes running activities lazily and omits expired terminal rows.
            if let current = known[key], deferredEndTasks[key] != nil ||
                (!CodegActivityState.isTerminal(current.state) && Date().timeIntervalSince1970 * 1000 - Double(current.updatedAt) < 60_000) { continue }
            enqueue(for: key) { [weak self] in
                guard let self, self.generation == gen else { return }
                await self.endMissing(key)
            }
        }
        notifyActiveCount()
    }

    private func endMissing(_ key: String) async {
        known[key] = nil
        deliveries.removeValue(forKey: key)?.cancel()
        submitted[key] = nil
        ranker.remove(key)
        lastSummaryPushAt[key] = nil
        if liveSnapshots.removeValue(forKey: key) != nil {
            publishSnapshots()
        }
        guard let activity = activities.removeValue(forKey: key) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
        notifyActiveCount()
    }

    private func notify(_ update: ActivityUpdate) async {
        ClientLog.shared.record("activity", "notification state=\(update.state)")
        // Foreground notifications are handled by in-app banners; never post a duplicate system banner while active & unlocked.
        if UIApplication.shared.applicationState == .active && !isDeviceLocked {
            return
        }
        guard let link = CodegActivityLink.url(
            sessionId: update.sessionId,
            serverId: update.serverId,
            turnId: update.turnId
        ) else { return }
        guard !isLiveActivityEnabled, await notificationAllowed(), !isLiveActivityEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        if let previous = notificationIds[key] {
            center.removePendingNotificationRequests(withIdentifiers: [previous])
            center.removeDeliveredNotifications(withIdentifiers: [previous])
        }
        let identifier = "codeg.activity.\(UUID().uuidString)"
        notificationIds[key] = identifier
        let content = UNMutableNotificationContent()
        let titlePart = update.sessionTitle.isEmpty || update.sessionTitle == "Codeg" ? "" : " · \(update.sessionTitle)"
        content.title = "Codeg\(titlePart)"
        content.body = Self.alertBody(for: update, maxChars: 120)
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
            // Only prompt while app is active; iOS cannot show the authorization sheet in background.
            guard UIApplication.shared.applicationState == .active, !askedNotificationAuth else { return false }
            askedNotificationAuth = true
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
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

    nonisolated private static func contentState(
        for update: ActivityUpdate
    ) -> CodegActivityAttributes.ContentState {
        var state = CodegActivityAttributes.ContentState(
                turnId: update.turnId,
                activityState: update.state,
                startedAt: Double(update.startedAt > 0 ? update.startedAt : update.updatedAt),
                updatedAt: Double(update.updatedAt),
                sessionTitle: update.sessionTitle,
                agentName: update.agentName,
                phaseLabel: update.phaseLabel,
                summaryText: update.summaryText,
                agentType: update.agentType,
                commandDescription: update.commandDescription,
                promptSuggestion: nil,
                pendingActionTitle: update.pendingActionTitle,
                pendingRequestId: update.pendingRequestId,
                pendingAllowOptionId: update.pendingAllowOptionId,
                pendingDenyOptionId: update.pendingDenyOptionId,
                connectionId: update.connectionId
            )
        state.detail = update.detail
        state.sessionTitle = String(state.sessionTitle.prefix(88))
        state.pendingActionTitle = state.pendingActionTitle.map { String($0.prefix(120)) }
        // Leave room for the static activity attributes within ActivityKit's 4 KB limit.
        while state.detail?.steps?.isEmpty == false, (try? JSONEncoder().encode(state).count) ?? 0 > 3600 {
            state.detail?.steps?.removeFirst()
        }
        return state
    }

    nonisolated private static func freshStaleDate(_ updatedAt: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(updatedAt) / 1000)
            .addingTimeInterval(30 * 60)
    }

    nonisolated static func serverKey(_ serverId: String) -> String {
        UUID(uuidString: serverId)?.uuidString.lowercased() ?? serverId.lowercased()
    }

    nonisolated static func activityKey(serverId: String, sessionId: String) -> String {
        serverKey(serverId) + "|" + sessionId
    }

    nonisolated static func activitiesURL(base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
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
    var startedAt: Int64
    var updatedAt: Int64
    var serverUpdatedAt: Int64? = nil
    var sessionTitle: String
    var cleanTitle: String = ""
    var agentName: String
    var connectionId: String? = nil
    var serverTurnId: String? = nil
    var pendingRequestId: String? = nil
}

private enum UpdateSource {
    case live
    case reconcile
}

private struct ActivityUpdate {
    var phase: ActivityRefreshPhase {
        ActivityRefreshPhase(state: state, label: phaseLabel, command: commandDescription)
    }
    var serverId: String
    var sessionId: String
    var turnId: String
    var state: String
    var startedAt: Int64
    var updatedAt: Int64
    var sessionTitle: String
    var agentName: String
    var phaseLabel: String
    var summaryText: String
    var agentType: String?
    var commandDescription: String?
    var promptSuggestion: String?
    var pendingActionTitle: String?
    var pendingRequestId: String?
    var pendingAllowOptionId: String?
    var pendingDenyOptionId: String?
    var connectionId: String?
    var detail: IslandDetail?
    var forceRefresh: Bool
    var newTurn: Bool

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
        self.startedAt = Self.millis(payload["startedAt"]) ?? 0
        self.updatedAt = updatedAt
        self.sessionTitle = (payload["sessionTitle"] as? String) ?? ""
        self.agentName = (payload["agentName"] as? String) ?? ""
        self.phaseLabel = (payload["phaseLabel"] as? String) ?? ""
        self.summaryText = CodegPlainText.cleanSummary((payload["summaryText"] as? String) ?? "", maxChars: 150)
        self.agentType = payload["agentType"] as? String
        self.commandDescription = payload["commandDescription"] as? String
        self.promptSuggestion = payload["promptSuggestion"] as? String
        self.pendingActionTitle = payload["pendingActionTitle"] as? String
        self.pendingRequestId = payload["pendingRequestId"] as? String
        self.pendingAllowOptionId = payload["pendingAllowOptionId"] as? String
        self.pendingDenyOptionId = payload["pendingDenyOptionId"] as? String
        self.connectionId = payload["connectionId"] as? String
        self.detail = payload["islandDetail"] as? IslandDetail
        self.newTurn = payload["newTurn"] as? Bool ?? false
        self.forceRefresh = (payload["forceRefresh"] as? Bool) ?? false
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

private struct ServerCredentials: Equatable {
    var name: String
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
        self.name = payload["name"] as? String ?? ""
        self.baseURL = baseURL
        self.token = trimmed
        self.serverId = serverId
    }
}

final class ActivityNotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ActivityNotificationRelay()
    var onOpen: (@MainActor (URL) -> Void)?
    @MainActor private var queued: URL?
    @MainActor private var ready = false

    @MainActor
    func setReady(_ value: Bool) {
        ready = value
        guard value, let url = queued else { return }
        queued = nil
        onOpen?(url)
    }

    @MainActor
    func receive(_ url: URL) {
        guard ready else {
            queued = url
            return
        }
        onOpen?(url)
    }

    @MainActor
    func take(ready readyState: Bool) -> URL? {
        ready = readyState
        guard readyState else { return nil }
        let url = queued
        queued = nil
        return url
    }

    static func destination(_ info: [AnyHashable: Any]) -> URL? {
        if let raw = info["url"] as? String, let url = URL(string: raw), CodegActivityLink.parse(url) != nil {
            return url
        }
        guard let serverId = info["serverId"] as? String, let sessionId = info["sessionId"] as? String else { return nil }
        return CodegActivityLink.url(sessionId: sessionId, serverId: serverId, turnId: info["turnId"] as? String)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let url = Self.destination(response.notification.request.content.userInfo) else { return }
        await MainActor.run { receive(url) }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        _ = center
        // Foreground alerts use the in-app banner; suppress duplicate system banners while active.
        let isActive = await MainActor.run {
            UIApplication.shared.applicationState == .active
        }
        if isActive {
            return []
        }
        return [.banner, .sound]
    }
}
