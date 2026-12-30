import ActivityKit
import UIKit

/// One latest-value mailbox per activity. Returning from update() is not an acknowledgement.
@MainActor
final class ActivityDelivery {
    typealias State = CodegActivityAttributes.ContentState
    typealias Frame = ActivityContent<State>
    private let category: String
    private let delays: [TimeInterval]
    private let read: () -> State?
    private let readScore: () -> Double?
    private let send: (Frame, AlertConfiguration?) async -> Void
    private var pending: Frame?
    private var pendingAlert: AlertConfiguration?
    private var retry: Task<Void, Never>?
    private var retryAt: TimeInterval = 0
    private var lastSent: State?
    private var lastSentScore: Double?
    private var failures = 0
    private var sending = false
    private var cancelled = false

    convenience init(_ activity: Activity<CodegActivityAttributes>, category: String) {
        func current() -> Activity<CodegActivityAttributes>? {
            let item = Activity<CodegActivityAttributes>.activities.first { $0.id == activity.id } ?? activity
            return item.activityState == .ended || item.activityState == .dismissed ? nil : item
        }
        self.init(category: category, read: { current()?.content.state },
                  readScore: { current()?.content.relevanceScore }) { frame, alert in
            await current()?.update(frame, alertConfiguration: alert)
        }
    }

    init(category: String, delays: [TimeInterval] = [1.5, 4, 8, 15, 30], read: @escaping () -> State?,
         readScore: @escaping () -> Double? = { nil },
         send: @escaping (Frame, AlertConfiguration?) async -> Void) {
        self.category = category
        self.delays = delays
        self.read = read
        self.readScore = readScore
        self.send = send
    }

    func submit(_ frame: Frame, alert: AlertConfiguration?) async {
        guard !cancelled else { return }
        let next = frame.state
        let old = pending?.state
        let observed = read()
        let scoreChanged = pending.map { $0.relevanceScore != frame.relevanceScore }
            ?? (readScore().map { $0 != frame.relevanceScore } ?? false)
        let urgent = scoreChanged || next.activityState != CodegActivityState.running || old?.turnId != next.turnId ||
            old?.startedAt != next.startedAt || old?.activityState != next.activityState
        pending = frame
        pendingAlert = alert
        // A late acknowledgement belongs to the sent frame, even if pending has moved on.
        let sentScoreMatches = lastSentScore.map { sent in readScore().map { $0 == sent } ?? true } ?? true
        let budgetExhaustedForFreshFrame = retry == nil && failures >= delays.count
            && (lastSent != next || scoreChanged)
        if urgent || budgetExhaustedForFreshFrame || (lastSent != nil && observed == lastSent && sentScoreMatches) {
            failures = 0
        }
        if !urgent, retry != nil, failures > 0 {
            let remaining = retryAt - ProcessInfo.processInfo.systemUptime
            // Only quiet retries may back off for tens of seconds. Never postpone a scheduled flush.
            if let interval = delays.first, remaining > interval { scheduleRetry(after: interval) }
            ClientLog.shared.record(category, "coalesced revision=\(Int64(next.updatedAt)) observed=\(Int64(observed?.updatedAt ?? 0)) waitMs=\(Int(max(0, retryAt - ProcessInfo.processInfo.systemUptime) * 1000))")
            return
        }
        await flush(reason: "submit")
    }

    /// ActivityKit updates `contentUpdates` asynchronously after `update()` returns.
    /// Feed confirmed frames back so backoff clears immediately and newer pending frames flush without waiting.
    func observeConfirmed(_ observed: Frame) async {
        guard !cancelled else { return }
        if let sent = lastSent, observed.state == sent,
           (lastSentScore == nil || observed.relevanceScore == lastSentScore) {
            failures = 0
        }
        guard let pending else { return }
        if (observed.state == pending.state && observed.relevanceScore == pending.relevanceScore)
            || observed.state.updatedAt > pending.state.updatedAt {
            clear()
            return
        }
        if retry != nil && !sending {
            failures = 0
            await flush(reason: "ack")
        }
    }

    func resume() async {
        guard pending != nil, !cancelled else { return }
        failures = 0
        pendingAlert = nil
        await flush(reason: "resume")
    }

    func cancel() {
        cancelled = true
        clear()
    }

    private func clear() {
        retry?.cancel()
        retry = nil
        lastSent = nil
        lastSentScore = nil
        pending = nil
        pendingAlert = nil
        failures = 0
    }

    private func flush(reason: String) async {
        guard !sending, !cancelled else { return }
        retry?.cancel()
        retry = nil
        sending = true
        defer { sending = false }
        while let frame = pending, !cancelled {
            let expected = frame.state
            let scoreMatches = readScore().map { $0 == frame.relevanceScore } ?? true
            guard let observed = read(), (observed != expected || !scoreMatches), observed.updatedAt <= expected.updatedAt else {
                clear()
                return
            }
            let alert = pendingAlert
            pendingAlert = nil
            let background = UIApplication.shared.applicationState == .background
            ClientLog.shared.record(category, "\(reason) revision=\(Int64(expected.updatedAt)) score=\(Int(frame.relevanceScore)) bytes=\((try? JSONEncoder().encode(expected).count) ?? 0) alert=\(alert != nil) background=\(background) attempt=\(failures + 1)")
            lastSent = expected
            lastSentScore = frame.relevanceScore
            let start = ProcessInfo.processInfo.systemUptime
            await send(frame, alert)
            guard !cancelled, pending?.state == expected, pending?.relevanceScore == frame.relevanceScore else { continue }
            guard let actual = read() else { clear(); return }
            let actualScoreMatches = readScore().map { $0 == frame.relevanceScore } ?? true
            ClientLog.shared.record(category, "returned ms=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) expected=\(Int64(expected.updatedAt)) revision=\(Int64(actual.updatedAt)) matches=\(actual == expected && actualScoreMatches)")
            if (actual == expected && actualScoreMatches) || actual.updatedAt > expected.updatedAt { clear(); return }
            // Keep the last unconfirmed frame even after the bounded retry budget runs out.
            guard failures < delays.count else { return }
            let delay = delays[failures]
            failures += 1
            scheduleRetry(after: delay)
            return
        }
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retry?.cancel()
        retryAt = ProcessInfo.processInfo.systemUptime + delay
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            await self.flush(reason: "retry")
        }
    }
}
