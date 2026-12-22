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
            // Foreground (including currently viewed chat): always use in-app banner, never system notification.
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
    private var voicePreviews: [String: IslandVoice] = [:]
    private var submitted: [String: CodegActivityAttributes.ContentState] = [:]
    private var activities: [String: Activity<CodegActivityAttributes>] = [:]
    private var known: [String: KnownActivity] = [:]
    private var deduplicator = ActivityNotificationDeduplicator()
    private var notificationIds: [String: String] = [:]
    private var credentials: ServerCredentials?
    private var observers: [NSObjectProtocol] = []
    private var chain: Task<Void, Never>?
    private var chainToken: UInt64 = 0
    private var generation = 0
    private var syncing = false
    private var askedNotificationAuth = false
    private let activityLog = Logger(subsystem: "app.codeg.mobile", category: "LiveActivity")
    private var lastSummaryPushAt: [String: TimeInterval] = [:]
    private var lastPhase: [String: ActivityRefreshPhase] = [:]
    private var pendingSummaries: [String: ActivityUpdate] = [:]
    private var summaryTasks: [String: Task<Void, Never>] = [:]
    private var lastExpansion: [String: Date] = [:]
    private var visibleSessionId: String?
    private var focus = ActivityFocus()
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
    var onForegroundBanner: ((_ sessionId: String, _ title: String, _ subtitle: String, _ isError: Bool, _ isWaiting: Bool) -> Void)?
    var onEnrichActivity: ((_ sessionId: String) async -> (title: String?, agentName: String?, connectionId: String?)?)?

    // ActivityAttributes (including the deep-link target) are immutable. Retire the old
    // presentation without cancelling its ACP connection or changing the turn clock.
    func selectActivity(serverId: UUID, sessionId: String?) {
        let target = sessionId.map { Self.activityKey(serverId: serverId.uuidString, sessionId: $0) }
        guard focus.select(target) else { return }
        for key in Array(activities.keys) where !focus.accepts(key) {
            observation.removeValue(forKey: key)?.cancel()
            deferredEndTasks.removeValue(forKey: key)?.cancel()
            summaryTasks.removeValue(forKey: key)?.cancel()
            pendingSummaries[key] = nil
            lastSummaryPushAt[key] = nil
            lastPhase[key] = nil
            lastExpansion[key] = nil
            submitted[key] = nil
            voicePreviews[key] = nil
            if let old = activities.removeValue(forKey: key) {
                Task { await old.end(nil, dismissalPolicy: .immediate) }
            }
        }
        notifyActiveCount()
    }

    func setVisibleSessionId(_ sessionId: String?) {
        visibleSessionId = sessionId
        relay.visibleSessionId = sessionId
    }

    init(emit: @escaping NativeEmit, session: URLSession? = nil, defaults: UserDefaults = .standard) {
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
        lastExpansion.removeAll()
        voicePreviews.removeAll()
        submitted.removeAll()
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
            guard let next = ServerCredentials(payload: payload) else { return }
            credentials = next
            Task { [weak self] in await self?.syncFromServer() }
        case "activity.sync":
            Task { [weak self] in await self?.syncFromServer() }
        case "activity.suspend":
            enqueue { [weak self] in
                await self?.markStale()
            }
        default:
            break
        }
    }

    var hasPendingUpdates: Bool { chain != nil }

    func flushPendingUpdates() async {
        await chain?.value
    }

    func reset() {
        generation += 1
        chainToken &+= 1
        chain?.cancel()
        chain = nil
        credentials = nil
        known.removeAll()
        deduplicator.reset()
        focus = ActivityFocus()
        notificationIds.removeAll()
        lastSummaryPushAt.removeAll()
        lastPhase.removeAll()
        lastExpansion.removeAll()
        for task in summaryTasks.values { task.cancel() }
        summaryTasks.removeAll()
        pendingSummaries.removeAll()
        for task in observation.values { task.cancel() }
        observation.removeAll()
        submitted.removeAll()
        voicePreviews.removeAll()
        for task in deferredEndTasks.values { task.cancel() }
        deferredEndTasks.removeAll()
        let live = activities
        activities.removeAll()
        onActiveCountChanged?(0)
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

    func updateVoiceOverlay(serverId: String, sessionId: String, voice: IslandVoice?) {
        guard isLiveActivityEnabled else { return }
        let key = Self.activityKey(serverId: serverId, sessionId: sessionId)
        voicePreviews[key] = voice
        enqueue { [weak self] in
            guard let self, self.isLiveActivityEnabled, let activity = self.activities[key],
                  self.voicePreviews[key] == voice else { return }
            var next = self.submitted[key] ?? activity.content.state
            next.voice = voice
            next.isRecordingVoice = voice?.stage == .recording
            next.updatedAt = Date().timeIntervalSince1970 * 1000
            self.submitted[key] = next
            await activity.update(ActivityContent(state: next, staleDate: Self.freshStaleDate(Int64(next.updatedAt))))
        }
    }

    /// Coalesce text before the serial ActivityKit queue. A quiet stream still delivers its final chunk.
    private func submitLive(_ update: ActivityUpdate) {
        let key = Self.activityKey(serverId: update.serverId, sessionId: update.sessionId)
        let elapsed = ProcessInfo.processInfo.systemUptime - (lastSummaryPushAt[key] ?? 0)
        let delay = update.phase.delay(after: lastPhase[key], elapsed: elapsed, newTurn: update.newTurn)
        if delay > 0 && !update.forceRefresh {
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
        enqueue { [weak self] in await self?.apply(update, source: .live) }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = chain
        let captured = generation
        chainToken &+= 1
        let myToken = chainToken
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == captured, !Task.isCancelled else { return }
            await operation()
            if self.chainToken == myToken {
                self.chain = nil
            }
        }
        chain = next
    }

    private func observeLifecycle() {
        let center = NotificationCenter.default
        // Note: Do NOT immediately markStale() on didEnterBackgroundNotification!
        // With BackgroundKeepAlive active, WebSocket updates continue updating Dynamic Island live.
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isDeviceLocked = false
                await self?.syncFromServer()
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
        if !focus.accepts(key), !isWaitingOrTerminal {
            ClientLog.shared.record("activity", "skip unfocused")
            return
        }
        if let active = activities[key], active.activityState == .dismissed || active.activityState == .ended {
            observation.removeValue(forKey: key)?.cancel()
            activities[key] = nil
            submitted[key] = nil
            voicePreviews[key] = nil
            ClientLog.shared.record("activity", "detached expired instance")
        }
        if source == .reconcile, let previous, update.updatedAt < previous.updatedAt {
            return
        }
        if update.state == CodegActivityState.running {
            deduplicator.noteRunning(sessionKey: key, newTurn: update.newTurn)
        }
        let stateChanged = previous?.turnId != update.turnId
            || previous?.state != update.state
            || previous?.pendingRequestId != update.pendingRequestId
        let now = Date()
        // ActivityKit's observed state may still be one or more updates behind the stream.
        let current = submitted[key] ?? activities[key]?.content.state
        if source == .live, !stateChanged, !update.forceRefresh, !update.newTurn,
           current?.phaseLabel == update.phaseLabel, current?.summaryText == update.summaryText,
           current?.detail == update.detail,
           current?.commandDescription == update.commandDescription, current?.sessionTitle == update.sessionTitle {
            return
        }

        var resolvedTitle = update.sessionTitle.isEmpty ? (previous?.sessionTitle ?? "Codeg") : update.sessionTitle
        var resolvedAgent = update.agentName.isEmpty ? (previous?.agentName ?? "") : update.agentName
        var resolvedConnId = (update.connectionId?.isEmpty == false) ? update.connectionId : previous?.connectionId

        if source == .reconcile, (resolvedTitle.isEmpty || resolvedTitle == "Codeg" || resolvedAgent.isEmpty || resolvedConnId == nil),
           let enricher = onEnrichActivity,
           let extra = await enricher(update.sessionId) {
            if (resolvedTitle.isEmpty || resolvedTitle == "Codeg"), let t = extra.title, !t.isEmpty {
                resolvedTitle = t
            }
            if resolvedAgent.isEmpty, let a = extra.agentName, !a.isEmpty {
                resolvedAgent = a
            }
            if resolvedConnId == nil, let c = extra.connectionId, !c.isEmpty {
                resolvedConnId = c
            }
        }

        let activeStart = previous.flatMap { CodegActivityState.isTerminal($0.state) ? nil : $0.startedAt }
        let changedServerTurn = source == .reconcile && previous?.serverTurnId != nil
            && previous?.serverTurnId != update.turnId && update.startedAt > (previous?.updatedAt ?? 0)
        let resolvedStartedAt = TurnClock.resolve(previous: activeStart, incoming: update.startedAt,
                                                 now: update.updatedAt, newTurn: update.newTurn || changedServerTurn)
        if !CodegActivityState.isTerminal(update.state) {
            onTurnClock?(update.serverId, update.sessionId, resolvedStartedAt)
        }

        var enriched = update
        // The server activity index carries timestamps and status only.
        if source == .reconcile, let current, !changedServerTurn, current.activityState == update.state {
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

        known[key] = KnownActivity(
            turnId: enriched.turnId,
            state: enriched.state,
            startedAt: resolvedStartedAt,
            updatedAt: enriched.updatedAt,
            sessionTitle: resolvedTitle,
            agentName: resolvedAgent,
            connectionId: resolvedConnId,
            serverTurnId: source == .reconcile ? update.turnId : (update.newTurn ? nil : previous?.serverTurnId),
            pendingRequestId: enriched.pendingRequestId
        )

        enriched.voice = voicePreviews[key]
        enriched.isRecordingVoice = enriched.voice?.stage == .recording
        let content = Self.content(for: enriched, staleDate: Self.freshStaleDate(enriched.updatedAt))
        let gen = generation
        let isAppForeground = UIApplication.shared.applicationState == .active && !isDeviceLocked
        let locked = isDeviceLocked || !UIApplication.shared.isProtectedDataAvailable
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
            let elapsed = now.timeIntervalSince(lastExpansion[key] ?? .distantPast)
            let progressAlert = focus.accepts(key) && source == .live && !locked && !isAppForeground &&
                ActivityPreview.shouldExpand(state: enriched.state, newTurn: enriched.newTurn || previous?.state != enriched.state,
                                             newCommand: enriched.commandDescription != nil && current?.commandDescription != enriched.commandDescription,
                                             elapsed: elapsed)
            let needsAction = wantsAlert && enriched.state == CodegActivityState.waiting && !isAppForeground && !locked
            let alertConfig = progressAlert || needsAction ? Self.alertConfiguration(for: enriched) : nil
            if alertConfig != nil { lastExpansion[key] = now }

            if CodegActivityState.isTerminal(enriched.state) {
                if let activity = activities[key] {
                    submitted[key] = content.state
                    await publish(content, to: activity, alert: alertConfig)
                    deliveredViaLiveActivity = true
                    deferredEndTasks[key]?.cancel()
                    deferredEndTasks[key] = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 300_000_000_000)
                        guard !Task.isCancelled, let self, self.generation == gen else { return }
                        guard let current = self.activities[key],
                              CodegActivityState.isTerminal(self.submitted[key]?.activityState ?? current.content.state.activityState) else { return }
                        self.submitted[key] = nil
                        self.voicePreviews[key] = nil
                        self.activities.removeValue(forKey: key)
                        self.observation.removeValue(forKey: key)?.cancel()
                        await current.end(current.content, dismissalPolicy: .immediate)
                    }
                }
            } else if let activity = activities[key] {
                submitted[key] = content.state
                await publish(content, to: activity, alert: alertConfig)
                deliveredViaLiveActivity = true
                guard generation == gen else { return }
            } else if focus.accepts(key), ActivityAuthorizationInfo().areActivitiesEnabled {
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
                    activities[key] = activity
                    submitted[key] = content.state
                    ClientLog.shared.record("activity", "created revision=\(enriched.updatedAt)")
                    observation[key] = Task { @MainActor in
                        for await observed in activity.contentUpdates {
                            guard !Task.isCancelled else { break }
                            ClientLog.shared.record("activity", "contentUpdates revision=\(Int64(observed.state.updatedAt)) state=\(observed.state.activityState)")
                        }
                    }
                    deliveredViaLiveActivity = true
                    if let alertConfig {
                        await activity.update(content, alertConfiguration: alertConfig)
                    }
                } catch {
                    ClientLog.shared.record("activity", "request failed code=\((error as NSError).code)")
                }
            }
        } else if let stale = activities.removeValue(forKey: key) {
            observation.removeValue(forKey: key)?.cancel()
            deferredEndTasks.removeValue(forKey: key)?.cancel()
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }

        defer {
            if generation == gen {
                notifyActiveCount()
            }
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
            let bannerTitle = enriched.sessionTitle.isEmpty || enriched.sessionTitle == "Codeg"
                ? (enriched.agentName.isEmpty ? "Codeg" : enriched.agentName)
                : enriched.sessionTitle
            let bannerBody = Self.alertBody(for: enriched, maxChars: 90)
            onForegroundBanner?(
                enriched.sessionId,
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

    private func publish(_ content: ActivityContent<CodegActivityAttributes.ContentState>,
                         to activity: Activity<CodegActivityAttributes>, alert: AlertConfiguration?) async {
        let expected = content.state
        ClientLog.shared.record("activity", "submit revision=\(Int64(expected.updatedAt)) bytes=\((try? JSONEncoder().encode(expected).count) ?? 0) alert=\(alert != nil)")
        if let alert { await activity.update(content, alertConfiguration: alert) }
        else { await activity.update(content) }
        ClientLog.shared.record("activity", "returned revision=\(Int64(activity.content.state.updatedAt)) matches=\(activity.content.state == expected)")
        activityLog.info("ActivityKit revision=\(expected.updatedAt) readback=\(activity.content.state.updatedAt) terminal=\(CodegActivityState.isTerminal(expected.activityState))")
        let key = Self.activityKey(serverId: activity.attributes.serverId, sessionId: activity.attributes.sessionId)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.activities[key]?.id == activity.id,
                  self.submitted[key] == expected else { return }
            let observed = Activity<CodegActivityAttributes>.activities.first { $0.id == activity.id } ?? activity
            ClientLog.shared.record("activity", "check revision=\(Int64(observed.content.state.updatedAt)) matches=\(observed.content.state == expected)")
            guard observed.content.state != expected, observed.content.state.updatedAt <= expected.updatedAt else { return }
            self.enqueue { [weak self] in
                guard let self, self.isLiveActivityEnabled, self.activities[key]?.id == observed.id,
                      self.submitted[key] == expected, observed.content.state != expected,
                      observed.content.state.updatedAt <= expected.updatedAt else { return }
                self.activityLog.notice("Retry unconfirmed revision=\(expected.updatedAt)")
                await observed.update(content)
            }
        }
    }

    private static func alertConfiguration(for update: ActivityUpdate) -> AlertConfiguration {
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

    private func markStale() async {
        guard isLiveActivityEnabled else { return }
        let now = Date()
        for (key, activity) in activities {
            let state = submitted[key] ?? activity.content.state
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
        enqueue { [weak self] in
            guard let self, self.credentials?.serverId == credentials.serverId else { return }
            await self.reconcile(rows: rows, credentials: credentials, gen: gen)
        }
    }

    private func reconcile(rows: [Any], credentials: ServerCredentials, gen: Int) async {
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
            // The server publishes running activities lazily and omits expired terminal rows.
            if let current = known[key], deferredEndTasks[key] != nil ||
                (!CodegActivityState.isTerminal(current.state) && Date().timeIntervalSince1970 * 1000 - Double(current.updatedAt) < 60_000) { continue }
            await endMissing(key)
        }
        notifyActiveCount()
    }

    private func endMissing(_ key: String) async {
        known[key] = nil
        submitted[key] = nil
        voicePreviews[key] = nil
        lastSummaryPushAt[key] = nil
        guard let activity = activities.removeValue(forKey: key) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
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

    nonisolated private static func content(
        for update: ActivityUpdate,
        staleDate: Date?
    ) -> ActivityContent<CodegActivityAttributes.ContentState> {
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
                connectionId: update.connectionId,
                isRecordingVoice: update.isRecordingVoice
            )
        state.detail = update.detail
        state.voice = update.voice
        state.sessionTitle = String(state.sessionTitle.prefix(88))
        state.pendingActionTitle = state.pendingActionTitle.map { String($0.prefix(120)) }
        return ActivityContent(
            state: state,
            staleDate: staleDate,
            relevanceScore: CodegActivityState.isTerminal(update.state) ? 0.6 : 1.0
        )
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
    var sessionTitle: String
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
    var voice: IslandVoice?
    var detail: IslandDetail?
    var isRecordingVoice: Bool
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
        self.isRecordingVoice = (payload["isRecordingVoice"] as? Bool) ?? false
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

final class ActivityNotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ActivityNotificationRelay()
    var onOpen: (@MainActor (URL) -> Void)?
    @MainActor var visibleSessionId: String?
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
