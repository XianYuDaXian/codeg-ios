import XCTest
@testable import Codeg

final class ServerStatusCacheTests: XCTestCase {
    @MainActor
    func testCoalescesAndThrottles() async throws {
        let cache = ServerStatusCache()
        let a = UUID(), b = UUID()
        let first = try XCTUnwrap(cache.begin(a))
        let second = try XCTUnwrap(cache.begin(b))
        XCTAssertNil(cache.begin(a))
        let ok = ServerProbeState(ok: true, latencyMs: 23, message: "ok")
        cache.finish(a, ticket: first, result: ok)
        XCTAssertTrue(cache.results.isEmpty)
        cache.finish(b, ticket: second, result: ok)
        XCTAssertEqual(cache.results, [a: ok, b: ok])
        XCTAssertNil(cache.begin(b))
        XCTAssertNotNil(cache.begin(b, now: Date().addingTimeInterval(11)))
        XCTAssertEqual(cache.results[b], ok)
    }

    @MainActor
    func testExplicitProbeWinsAndDeletionIgnoresLateReply() async throws {
        let cache = ServerStatusCache(), id = UUID()
        let old = try XCTUnwrap(cache.begin(id))
        let manual = try XCTUnwrap(cache.begin(id, manual: true))
        let ok = ServerProbeState(ok: true, latencyMs: 9, message: "ok")
        cache.finish(id, ticket: manual, result: ok, manual: true)
        cache.finish(id, ticket: old, result: ServerProbeState(ok: false, message: "failed"))
        XCTAssertEqual(cache.results[id], ok)
        let another = try XCTUnwrap(cache.begin(id, manual: true))
        cache.invalidate(id)
        cache.finish(id, ticket: another, result: ok)
        XCTAssertNil(cache.results[id])
    }

    @MainActor
    func testSlowPeerDoesNotBlockHealthyPeer() async throws {
        let cache = ServerStatusCache(), id = UUID()
        let first = try XCTUnwrap(cache.begin(id))
        _ = cache.begin(UUID())
        cache.finish(id, ticket: first, result: ServerProbeState(ok: true, latencyMs: 10, message: "ok"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(cache.results[id]?.latencyMs, 10)
    }
}
