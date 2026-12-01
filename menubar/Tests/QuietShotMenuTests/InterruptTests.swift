import Foundation
import XCTest
@testable import QuietShotMenu

private final class FakeRegistrar: PauseKeyRegistrar {
    var installed = 0
    var removed = 0
    var failure = false
    var mapping = PauseKeyMapping(keyCode: 30, layout: Data([1]))
    var callbacks: [() -> Void] = []
    func resolve(_ key: String) throws -> PauseKeyMapping { mapping }
    func register(_ mapping: PauseKeyMapping, pressed: @escaping () -> Void) throws {
        if failure { throw NSError(domain: "registration conflict", code: 1) }
        installed += 1; callbacks.append(pressed)
    }
    func unregister() { removed += 1 }
}

final class InterruptTests: XCTestCase {
    // Actual shell/controller crossing; all children are file-only fixtures and
    // every lease is below the explicitly supplied test artifact directory.
    func testAcceptedPauseSurvivesRealWrapperReadinessCleanup() throws {
        try wrapperCrossing(press: true, natural: false)
    }

    func testAcceptedPauseSurvivesRealWrapperNaturalCompletion() throws {
        try wrapperCrossing(press: true, natural: true)
    }

    func testOrdinarySuccessDoesNotPauseRealQueuedSuccessor() throws {
        try wrapperCrossing(press: false, natural: true)
    }

    func testReadinessLossWithoutHumanPressDoesNotInventPause() throws {
        try wrapperCrossing(press: false, natural: false)
    }

    func testDeliberateResumeWhilePendingIsNotUndoneByDuplicateOrRetry() throws {
        let base = try XCTUnwrap(ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"])
        let dir = URL(fileURLWithPath: base).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try "owner=test\ngeneration=one\nexpires=200\ninterrupt_key=ü\ninput_plan=ascii-closed-v1\n".write(to: dir.appendingPathComponent("screen/meta"), atomically: true, encoding: .utf8)
        let registrar = FakeRegistrar()
        let controller = PauseController(directory: dir, registrar: registrar, now: { 100 }, display: { _ in })
        let queue = QueueState(leaseDirectory: dir, idle: { 0 }, scheduled: false)
        controller.refresh()
        try fm.createDirectory(at: dir.appendingPathComponent(".mutex"), withIntermediateDirectories: false)
        registrar.callbacks[0]()
        queue.refresh(); XCTAssertTrue(queue.paused, "acceptance is durable before mutex availability")
        queue.setPaused(false)
        registrar.callbacks[0](); controller.refresh()
        queue.refresh(); XCTAssertFalse(queue.paused, "duplicate pending press cannot replay queue intent")
        try fm.removeItem(at: dir.appendingPathComponent(".mutex"))
        controller.refresh()
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("screen/interrupt").path), "Resume does not revive the original run")
        queue.refresh(); XCTAssertFalse(queue.paused, "per-run cancellation retry cannot undo Resume")
        registrar.callbacks[0](); controller.refresh()
        queue.refresh(); XCTAssertFalse(queue.paused)
    }

    private func wrapperCrossing(press: Bool, natural: Bool) throws {
        let fm = FileManager.default
        let base = try XCTUnwrap(ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"])
        let dir = URL(fileURLWithPath: base).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lease = repo.appendingPathComponent("bin/quietshot-lease")
        let fixture = repo.appendingPathComponent("tests/interrupt-fixture.sh")
        XCTAssertTrue(fm.fileExists(atPath: lease.path))
        XCTAssertTrue(fm.fileExists(atPath: fixture.path))
        let leaseDir = dir.appendingPathComponent("lease")
        func spawn(_ args: [String]) throws -> Process {
            let p = Process(); p.executableURL = lease; p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["QUIETSHOT_LEASE_DIR"] = leaseDir.path
            env["TMPDIR"] = dir.path
            p.environment = env
            try p.run(); return p
        }
        func run(_ args: [String]) throws -> Int32 {
            let p = try spawn(args); p.waitUntilExit(); return p.terminationStatus
        }
        func waitFor(_ condition: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(12)
            var reached = condition()
            while !reached, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02); reached = condition()
            }
            guard reached else {
                XCTFail("bounded file-only child did not reach its barrier")
                throw NSError(domain: "crossing barrier timeout", code: 1)
            }
        }
        func cooperativeChild(_ mode: String, output: URL) throws -> Process {
            let child = Process(); child.executableURL = URL(fileURLWithPath: "/bin/bash")
            child.arguments = [fixture.path, "crossing", mode, output.path]
            var environment = ProcessInfo.processInfo.environment
            environment["QUIETSHOT_LEASE_DIR"] = leaseDir.path
            environment["TMPDIR"] = dir.path
            child.environment = environment
            try child.run(); return child
        }
        let child = try cooperativeChild(natural ? "hold" : "child", output: dir)
        let meta = leaseDir.appendingPathComponent("screen/meta")
        let mutex = leaseDir.appendingPathComponent(".mutex")
        defer {
            try? fm.removeItem(at: mutex)
            try? Data().write(to: dir.appendingPathComponent("finish"))
            child.waitUntilExit()
        }
        try waitFor { fm.fileExists(atPath: meta.path) }
        let registrar = FakeRegistrar()
        let controller = PauseController(directory: leaseDir, registrar: registrar, display: { _ in })
        try waitFor { controller.refresh(); return !registrar.callbacks.isEmpty }
        try waitFor { fm.fileExists(atPath: dir.appendingPathComponent("started").path) }
        // Compete with a real heartbeat, but never steal its mutex.
        try waitFor { mkdir(mutex.path, 0o700) == 0 }
        try "\(Int(Date().timeIntervalSince1970))\n".write(to: mutex.appendingPathComponent("at"), atomically: true, encoding: .utf8)
        if press {
            registrar.callbacks[0]()
            XCTAssertEqual(controller.title, "Requesting stop…")
        }
        if natural {
            try Data().write(to: dir.appendingPathComponent("finish"))
        } else {
            try waitFor { fm.fileExists(atPath: dir.appendingPathComponent("cleaned").path) }
        }
        try fm.removeItem(at: mutex)
        // Let the real wrapper release BEFORE any controller retry.
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, natural ? 0 : 75)
        XCTAssertFalse(fm.fileExists(atPath: meta.path))
        controller.refresh()
        let paused = leaseDir.appendingPathComponent("paused")
        XCTAssertEqual(fm.fileExists(atPath: paused.path), press)
        print("crossing: queue pause preserved after owned release: \(fm.fileExists(atPath: paused.path)); human press: \(press)")
        if press {
            let attempted = try run(["reserve", "--owner", "successor", "--idle", "0", "--wait", "0"])
            XCTAssertNotEqual(attempted, 0,
                              "accepted human pause must block actual shell reserve after cleanup")
            if attempted == 0 {
                // Retain the semantic failure above, clean only this test's
                // successor, and avoid cascading waiter timeouts in mutants.
                XCTAssertEqual(try run(["release", "--owner", "successor"]), 0)
                return
            }
            let queued = try spawn(["reserve", "--owner", "queued-successor", "--idle", "0", "--wait", "8"])
            defer { queued.waitUntilExit() }
            try waitFor {
                let text = try? String(contentsOf: leaseDir.appendingPathComponent("waiters/queued-successor"), encoding: .utf8)
                return text?.contains("reason=paused\n") == true
            }
            XCTAssertTrue(queued.isRunning)
            XCTAssertFalse(fm.fileExists(atPath: meta.path), "queued successor cannot acquire after owned release")
            XCTAssertEqual(try run(["resume"]), 0)
            try waitFor { !queued.isRunning }
            XCTAssertEqual(queued.terminationStatus, 0, "deliberate Resume admits the actual queued successor")
            XCTAssertEqual(try run(["release", "--owner", "queued-successor"]), 0)
        }
        XCTAssertEqual(try run(["reserve", "--owner", "successor", "--idle", "0", "--wait", "0"]), 0)
        let successor = try Data(contentsOf: meta)
        registrar.callbacks[0](); controller.refresh()
        XCTAssertEqual(try Data(contentsOf: meta), successor, "foreign active ownership is untouched")
        XCTAssertFalse(fm.fileExists(atPath: leaseDir.appendingPathComponent("screen/interrupt").path))
        XCTAssertFalse(fm.fileExists(atPath: paused.path), "old callback cannot undo deliberate Resume")
        XCTAssertEqual(try run(["release", "--owner", "successor"]), 0)

        // Positive protected dispatch and same-owner ABA: do not mistake failed
        // registration for a preserved pause. The actual wrapper starts again.
        let nextOutput = dir.appendingPathComponent("new-run")
        try fm.createDirectory(at: nextOutput, withIntermediateDirectories: false)
        let next = try cooperativeChild("hold", output: nextOutput)
        defer {
            try? Data().write(to: nextOutput.appendingPathComponent("finish"))
            next.waitUntilExit()
        }
        try waitFor { fm.fileExists(atPath: meta.path) }
        try waitFor { controller.refresh(); return registrar.callbacks.count == 2 }
        XCTAssertEqual(controller.title, "Ü: Pause")
        try waitFor { fm.fileExists(atPath: nextOutput.appendingPathComponent("started").path) }
        let replacement = try Data(contentsOf: meta)
        registrar.callbacks[0]()
        XCTAssertEqual(try Data(contentsOf: meta), replacement)
        XCTAssertFalse(fm.fileExists(atPath: leaseDir.appendingPathComponent("screen/interrupt").path))
        XCTAssertFalse(fm.fileExists(atPath: paused.path))
        try Data().write(to: nextOutput.appendingPathComponent("finish"))
        next.waitUntilExit(); XCTAssertEqual(next.terminationStatus, 0)
        print("crossing: fresh protected same-owner successor armed and dispatched; stale callback no-op")
    }

    func testLayoutAwareSelectionRegistersOnlyBareAndShiftAndRollsBackPartialConflict() throws {
        let translations = [KeyTranslation(code: 30, plain: "ü", shifted: "Ü"),
                            KeyTranslation(code: 31, plain: "ö", shifted: "Ö")]
        var installed: [UInt32] = [], canceled = 0
        var conflict = false
        let registrar = CarbonPauseRegistrar(layout: { (Data([1]), translations) }, install: { code, modifiers, callback in
            XCTAssertEqual(code, 30)
            installed.append(modifiers)
            if conflict && modifiers != 0 { throw NSError(domain: "conflict", code: 1) }
            return { canceled += 1 }
        })
        let mapping = try registrar.resolve("ü")
        XCTAssertEqual(mapping.keyCode, 30)
        XCTAssertThrowsError(try registrar.resolve("ä"))
        XCTAssertThrowsError(try registrar.resolve("x"))
        try registrar.register(mapping, pressed: {})
        XCTAssertEqual(installed, [0, 512], "no option/command/control capture")
        registrar.unregister()
        XCTAssertEqual(canceled, 2)
        installed = []; conflict = true
        XCTAssertThrowsError(try registrar.register(mapping, pressed: {}))
        XCTAssertEqual(canceled, 3, "partial install must be removed")
        let ambiguous = CarbonPauseRegistrar(layout: { (Data(), translations + translations) }, install: { _, _, _ in XCTFail("no registration"); return {} })
        XCTAssertThrowsError(try ambiguous.resolve("ü"))
        let wrongShift = CarbonPauseRegistrar(layout: { (Data(), [KeyTranslation(code: 30, plain: "ü", shifted: "+")]) }, install: { _, _, _ in XCTFail("no registration"); return {} })
        XCTAssertThrowsError(try wrongShift.resolve("ü"))
    }

    func testPhysicalCallbackWhileLeaseMutexBusyIsLatchedAndRetried() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "owner=test\ngeneration=one\nexpires=200\ninterrupt_key=ü\ninput_plan=ascii-closed-v1\n".write(to: dir.appendingPathComponent("screen/meta"), atomically: true, encoding: .utf8)
        let registrar = FakeRegistrar()
        let controller = PauseController(directory: dir, registrar: registrar, now: { 100 }, display: { _ in })
        controller.refresh()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".mutex"), withIntermediateDirectories: false)
        registrar.callbacks[0]()
        XCTAssertEqual(controller.title, "Requesting stop…")
        try FileManager.default.removeItem(at: dir.appendingPathComponent(".mutex"))
        controller.refresh()
        XCTAssertEqual(controller.title, "Stopping…")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen/interrupt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen/ready").path))
    }

    func testRegistrationFailureAndLayoutLossNeverAdvertiseReady() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let registrar = FakeRegistrar()
        registrar.failure = true
        let controller = PauseController(directory: dir, registrar: registrar, now: { 100 }, display: { _ in })
        func lease(_ generation: String, key: String = "ü", expiry: Int = 200) throws {
            try "owner=test\ngeneration=\(generation)\nexpires=\(expiry)\ninterrupt_key=\(key)\ninput_plan=ascii-closed-v1\n".write(to: dir.appendingPathComponent("screen/meta"), atomically: true, encoding: .utf8)
        }
        try lease("failure")
        controller.refresh()
        XCTAssertEqual(controller.title, "Pause unavailable")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen/ready").path))
        registrar.failure = false
        controller.refresh()
        XCTAssertEqual(registrar.installed, 0, "same failed generation cannot silently resume")
        try lease("next")
        controller.refresh()
        XCTAssertEqual(controller.title, "Ü: Pause")
        registrar.mapping = PauseKeyMapping(keyCode: 30, layout: Data([2]))
        controller.refresh()
        XCTAssertEqual(controller.title, "Pause unavailable")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen/ready").path))
        try lease("expired", expiry: 100)
        controller.refresh()
        XCTAssertEqual(controller.title, "")
        try lease("legacy", key: "")
        controller.refresh()
        XCTAssertEqual(controller.title, "")
        XCTAssertEqual(registrar.installed, 1)
    }

    func testVisibleRegistrationPrecedesFreshReadyAndStaleCallbackCannotPauseReplacement() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func lease(_ generation: String, key: String = "ü", expiry: Int = 200) throws {
            try "owner=same\ngeneration=\(generation)\nexpires=\(expiry)\ninterrupt_key=\(key)\ninput_plan=ascii-closed-v1\n".write(to: dir.appendingPathComponent("screen/meta"), atomically: true, encoding: .utf8)
        }
        let registrar = FakeRegistrar()
        var labels: [String] = []
        let controller = PauseController(directory: dir, registrar: registrar, now: { 100 }) { title in
            labels.append(title)
            if title == "Ü: Pause" { XCTAssertEqual(registrar.installed, 1) }
        }
        controller.refresh()
        XCTAssertEqual(registrar.installed, 0)
        try lease("first")
        controller.refresh()
        XCTAssertEqual(labels.last, "Ü: Pause")
        let ready = try String(contentsOf: dir.appendingPathComponent("screen/ready"), encoding: .utf8)
        XCTAssertTrue(ready.contains("generation=first\n"))
        XCTAssertTrue(ready.contains("expires=103\n"))
        try lease("second", key: "ä")
        registrar.callbacks[0]()
        XCTAssertEqual(labels.last, "Ü: Pause", "stale callback must not alter visible state")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("paused").path))
        controller.refresh()
        XCTAssertEqual(labels.last, "Ä: Pause")
        registrar.callbacks[1]()
        XCTAssertEqual(labels.last, "Stopping…")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("paused").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen/ready").path))
        let request = try String(contentsOf: dir.appendingPathComponent("screen/interrupt"), encoding: .utf8)
        registrar.callbacks[1]()
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("screen/interrupt"), encoding: .utf8), request)
        controller.refresh()
        XCTAssertEqual(registrar.installed, 2, "cancellation cannot rearm")
    }

    func testReplacementGrantUnregistersOldKeyWhileMutexIsUnavailable() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let meta = dir.appendingPathComponent("screen/meta")
        try "owner=test\ngeneration=one\nexpires=200\ninterrupt_key=ü\ninput_plan=ascii-closed-v1\n".write(to: meta, atomically: true, encoding: .utf8)
        let registrar = FakeRegistrar()
        let controller = PauseController(directory: dir, registrar: registrar, now: { 100 }, display: { _ in })
        controller.refresh()
        let removed = registrar.removed
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".mutex"), withIntermediateDirectories: false)
        try "owner=test\ngeneration=two\nexpires=200\ninterrupt_key=ä\ninput_plan=ascii-closed-v1\n".write(to: meta, atomically: true, encoding: .utf8)
        controller.refresh()
        XCTAssertEqual(controller.title, "")
        XCTAssertGreaterThan(registrar.removed, removed)
        XCTAssertEqual(registrar.installed, 1, "replacement registration waits for the mutex")
        registrar.callbacks[0]()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("paused").path))
        try FileManager.default.removeItem(at: dir.appendingPathComponent(".mutex"))
        controller.refresh()
        XCTAssertEqual(controller.title, "Ä: Pause")
        XCTAssertEqual(registrar.installed, 2)
    }

    func testExpiredGrantUnregistersEvenWhenMutexIsUnavailable() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_TEST_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("screen"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "owner=test\ngeneration=one\nexpires=200\ninterrupt_key=ü\ninput_plan=ascii-closed-v1\n".write(to: dir.appendingPathComponent("screen/meta"), atomically: true, encoding: .utf8)
        var now = 100
        let registrar = FakeRegistrar()
        let controller = PauseController(directory: dir, registrar: registrar, now: { now }, display: { _ in })
        controller.refresh()
        let removed = registrar.removed
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".mutex"), withIntermediateDirectories: false)
        now = 200
        controller.refresh()
        XCTAssertEqual(controller.title, "")
        XCTAssertGreaterThan(registrar.removed, removed)
        registrar.callbacks[0]()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("paused").path))
    }
}
