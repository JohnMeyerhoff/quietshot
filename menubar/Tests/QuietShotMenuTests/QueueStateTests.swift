import Foundation
import XCTest
@testable import QuietShotMenu

final class QueueStateTests: XCTestCase {
    private func fixture() throws -> (URL, QueueState, Waiter) {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("waiters"), withIntermediateDirectories: true)
        setenv("QUIETSHOT_LEASE_DIR", dir.path, 1)
        let waiter = Waiter(owner: "invited", label: "Invitation", idleRequired: 30,
                            waitingSeconds: 2, reason: "idle", token: "4242:100")
        try writeWaiter(waiter, in: dir)
        return (dir, QueueState(leaseDirectory: dir, idle: { 17 }, scheduled: false), waiter)
    }

    private func writeWaiter(_ waiter: Waiter, in dir: URL) throws {
        let body = "owner=\(waiter.owner)\nlabel=\(waiter.label)\nidle=\(waiter.idleRequired)\nsince=100\nreason=\(waiter.reason)\ntoken=\(waiter.token)\n"
        try body.write(to: dir.appendingPathComponent("waiters/invited"), atomically: true, encoding: .utf8)
    }

    private func approval(in dir: URL) -> URL { dir.appendingPathComponent("expedite/invited") }
    private func cleanup(_ dir: URL) {
        unsetenv("QUIETSHOT_LEASE_DIR")
        try? FileManager.default.removeItem(at: dir)
    }

    func testExpediteWritesOneUseApprovalForSelectedWaiter() throws {
        let (dir, state, waiter) = try fixture()
        defer { cleanup(dir) }
        XCTAssertEqual(state.idleSeconds, 17, "tests must use injected idle, not live HID")
        try state.expedite(waiter)
        let text = try String(contentsOf: approval(in: dir), encoding: .utf8)
        XCTAssertTrue(text.contains("token=4242:100\n"))
        XCTAssertTrue(text.contains("expires="))
    }

    func testExpediteRejectsPausedQueueEvenWithStaleMenuState() throws {
        let (dir, state, waiter) = try fixture()
        defer { cleanup(dir) }
        try "by=cli\n".write(to: dir.appendingPathComponent("paused"), atomically: true, encoding: .utf8)
        try state.expedite(waiter)
        XCTAssertFalse(FileManager.default.fileExists(atPath: approval(in: dir).path))
    }

    func testExpediteRejectsHeldScreenEvenWithStaleMenuState() throws {
        let (dir, state, waiter) = try fixture()
        defer { cleanup(dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        try state.expedite(waiter)
        XCTAssertFalse(FileManager.default.fileExists(atPath: approval(in: dir).path))
    }

    func testExpediteRejectsReplacedWaiterEvenWithStaleMenuState() throws {
        let (dir, state, waiter) = try fixture()
        defer { cleanup(dir) }
        let replacement = Waiter(owner: "invited", label: "Later", idleRequired: 30,
                                 waitingSeconds: 0, reason: "idle", token: "other")
        try writeWaiter(replacement, in: dir)
        try state.expedite(waiter)
        XCTAssertFalse(FileManager.default.fileExists(atPath: approval(in: dir).path))
    }

    func testExpediteRejectsNonIdleWaiter() throws {
        let (dir, state, waiter) = try fixture()
        defer { cleanup(dir) }
        let held = Waiter(owner: waiter.owner, label: waiter.label, idleRequired: 30,
                          waitingSeconds: 2, reason: "held by other", token: waiter.token)
        try writeWaiter(held, in: dir)
        state.refresh()
        try state.expedite(held)
        XCTAssertFalse(FileManager.default.fileExists(atPath: approval(in: dir).path))
    }
}
