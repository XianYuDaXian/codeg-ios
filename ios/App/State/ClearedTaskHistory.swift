import Foundation

struct ClearedTaskHistory {
    private struct Marker: Codable {
        let revision: Int?
        let connection: String?
        let seq: Int
        let clearedAt: Date
    }

    private let key: String
    private let defaults: UserDefaults
    private var markers: [String: Marker]

    init(server: UUID, scope: String, defaults: UserDefaults = .standard) {
        let key = "codeg.ios.clearedTasks.\(server).\(scope)"
        self.key = key
        self.defaults = defaults
        markers = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: Marker].self, from: $0)
        } ?? [:]
    }

    mutating func clear(_ id: String, revision: Int?, connection: String?, seq: Int) {
        markers[id] = Marker(revision: revision, connection: connection, seq: seq, clearedAt: Date())
        if markers.count > 512, let oldest = markers.min(by: { $0.value.clearedAt < $1.value.clearedAt }) {
            markers.removeValue(forKey: oldest.key)
        }
        save()
    }

    mutating func allows(_ id: String, running: Bool, revision: Int?, connection: String?, seq: Int,
                         spawned: Bool = false) -> Bool {
        guard let old = markers[id] else { return true }
        guard running else { return false }
        // Event numbers are comparable only within the same server connection.
        if let revision, let previous = old.revision {
            guard revision > previous else { return false }
        } else if old.connection == connection {
            guard connection != nil, seq > old.seq else { return false }
        } else if !spawned {
            return false
        }
        markers.removeValue(forKey: id)
        save()
        return true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(markers) { defaults.set(data, forKey: key) }
    }
}
