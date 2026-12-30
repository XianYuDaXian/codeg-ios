import Foundation
import Observation

struct ServerProbeState: Equatable {
    var ok: Bool
    var latencyMs: Int?
    var message: String
}

@MainActor @Observable
final class ServerStatusCache {
    private(set) var results: [UUID: ServerProbeState] = [:]
    @ObservationIgnored private var requested: [UUID: UUID] = [:]
    @ObservationIgnored private var checked: [UUID: Date] = [:]
    @ObservationIgnored private var pending: [UUID: ServerProbeState] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    func begin(_ id: UUID, manual: Bool = false, now: Date = Date()) -> UUID? {
        if !manual {
            guard requested[id] == nil else { return nil }
            if let last = checked[id], now.timeIntervalSince(last) < 10 { return nil }
        }
        let ticket = UUID()
        requested[id] = ticket
        return ticket
    }

    func invalidate(_ id: UUID) {
        requested[id] = nil
        checked[id] = nil
        pending[id] = nil
        if results[id] != nil { results[id] = nil }
    }

    func finish(_ id: UUID, ticket: UUID, result: ServerProbeState, manual: Bool = false) {
        guard requested[id] == ticket else { return }
        requested[id] = nil
        checked[id] = Date()
        pending[id] = result
        // Batch nearby completions, but don't wait for an offline server's timeout.
        if manual || requested.isEmpty { flush(); return }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { self?.flush() }
        }
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        let next = results.merging(pending) { _, new in new }
        pending.removeAll()
        if next != results { results = next }
    }
}

@MainActor @Observable
final class OverviewBadge {
    private(set) var count = 0
    private(set) var waiting = false

    func update(count: Int, waiting: Bool) {
        if self.count != count { self.count = count }
        if self.waiting != waiting { self.waiting = waiting }
    }
}
