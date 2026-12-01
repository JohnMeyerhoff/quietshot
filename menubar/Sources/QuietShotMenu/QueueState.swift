import Foundation
import IOKit
import Observation

/// One agent waiting for the screen.
struct Waiter: Identifiable, Equatable {
    var id: String { owner }
    let owner: String
    let label: String
    /// Seconds of quiet this waiter is holding out for (0 = it only wants the
    /// slot, not an idle machine).
    let idleRequired: Int
    let waitingSeconds: Int
    /// Why it is still waiting: "paused", "idle", or "held by <owner>".
    let reason: String
    /// Unique to this waiting invocation; approval must not carry to the next job.
    let token: String
}

/// Who currently owns the one screen slot.
struct Holder: Equatable {
    let owner: String
    let label: String
    let secondsLeft: Int
}

/// The lease directory, read live.
///
/// This is deliberately a *reader* of the same files `quietshot-lease`
/// writes, not a second implementation of the protocol: the shell script stays
/// the authority on granting the lease. This process writes only human decisions:
/// the pause flag and a single-use approval for a named waiting job.
@Observable
final class QueueState {
    private(set) var waiters: [Waiter] = []
    private(set) var holder: Holder?
    private(set) var paused = false
    private(set) var idleSeconds = 0

    private let leaseDir: URL
    private let idle: () -> Int
    private var timer: Timer?

    init(leaseDirectory: URL? = nil, idle: @escaping () -> Int = QueueState.hidIdleSeconds, scheduled: Bool = true) {
        let env = ProcessInfo.processInfo.environment["QUIETSHOT_LEASE_DIR"]
        leaseDir = leaseDirectory ?? URL(fileURLWithPath: env ?? "/tmp/quietshot-lease")
        self.idle = idle
        refresh()
        if scheduled {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    private var waitersDir: URL { leaseDir.appendingPathComponent("waiters") }
    private var pausedFile: URL { leaseDir.appendingPathComponent("paused") }
    private var expediteDir: URL { leaseDir.appendingPathComponent("expedite") }
    private var slotMeta: URL { leaseDir.appendingPathComponent("screen/meta") }

    // MARK: Reading

    func refresh() {
        idleSeconds = idle()
        paused = FileManager.default.fileExists(atPath: pausedFile.path)
        holder = readHolder()
        waiters = readWaiters()
    }

    /// `key=value` lines; the **last** value wins, matching `meta_get` in the
    /// shell — a renewed lease has its expiry rewritten, and reading the first
    /// line of a file mid-rewrite would show a stale one.
    private static func fields(of url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            out[String(line[line.startIndex..<eq])] = String(line[line.index(after: eq)...])
        }
        return out
    }

    private func readHolder() -> Holder? {
        let f = Self.fields(of: slotMeta)
        guard let owner = f["owner"], let expires = f["expires"].flatMap(Int.init) else { return nil }
        let left = expires - Int(Date().timeIntervalSince1970)
        // An expired lease is not a holder — the next shell call will reap it,
        // and showing it as live would send someone hunting for a dead agent.
        guard left > 0 else { return nil }
        return Holder(owner: owner, label: f["label"] ?? "", secondsLeft: left)
    }

    private func readWaiters() -> [Waiter] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: waitersDir, includingPropertiesForKeys: nil)
        else { return [] }
        let now = Int(Date().timeIntervalSince1970)
        return files.compactMap { url -> Waiter? in
            let f = Self.fields(of: url)
            guard let owner = f["owner"] else { return nil }
            // A waiter file is refreshed every couple of seconds; one that has
            // gone quiet for a minute belongs to a process that died.
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            if let mtime, Date().timeIntervalSince(mtime) > 60 { return nil }
            return Waiter(
                owner: owner,
                label: f["label"] ?? "",
                idleRequired: f["idle"].flatMap(Int.init) ?? 0,
                waitingSeconds: max(0, now - (f["since"].flatMap(Int.init) ?? now)),
                reason: f["reason"] ?? "",
                token: f["token"] ?? ""
            )
        }
        .sorted { $0.waitingSeconds > $1.waitingSeconds }
    }

    // MARK: Human decisions

    func setPaused(_ value: Bool) {
        if value {
            try? FileManager.default.createDirectory(at: leaseDir, withIntermediateDirectories: true)
            let body = "by=menu bar\nsince=\(Int(Date().timeIntervalSince1970))\n"
            try? body.write(to: pausedFile, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: pausedFile)
        }
        refresh()
    }

    /// Waive idle once for this live waiter; the shell still owns the screen slot.
    func expedite(_ waiter: Waiter) throws {
        let safeOwner = String(waiter.owner.map { character in
            character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character))
                ? character : "_"
        })
        let waiterFile = waitersDir.appendingPathComponent(safeOwner)
        let fields = Self.fields(of: waiterFile)
        let mtime = try? waiterFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard !waiter.token.isEmpty, waiter.idleRequired > 0, waiter.reason == "idle",
              fields["owner"] == waiter.owner, fields["token"] == waiter.token,
              fields["reason"] == "idle", (fields["idle"].flatMap(Int.init) ?? 0) > 0,
              let mtime, Date().timeIntervalSince(mtime) <= 60,
              !FileManager.default.fileExists(atPath: pausedFile.path),
              !FileManager.default.fileExists(atPath: leaseDir.appendingPathComponent("screen").path)
        else { refresh(); return }
        try FileManager.default.createDirectory(at: expediteDir, withIntermediateDirectories: true)
        let approval = "token=\(waiter.token)\nexpires=\(Int(Date().timeIntervalSince1970) + 30)\n"
        try approval.write(to: expediteDir.appendingPathComponent(safeOwner), atomically: true, encoding: .utf8)
        refresh()
    }

    /// Drop a lease whose TTL has run out — the same thing `screen-lease.sh
    /// reap` does, for when an agent died holding the screen.
    func reapExpired() {
        let f = Self.fields(of: slotMeta)
        guard let expires = f["expires"].flatMap(Int.init),
              expires <= Int(Date().timeIntervalSince1970) else { return }
        try? FileManager.default.removeItem(at: leaseDir.appendingPathComponent("screen"))
        refresh()
    }

    // MARK: Idle

    /// Seconds since the last keyboard or mouse event, from `IOHIDSystem`'s
    /// `HIDIdleTime` (nanoseconds) — the same source the shell script reads via
    /// `ioreg`, so the number in the menu is the number the gate uses.
    static func hidIdleSeconds() -> Int {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOHIDSystem"),
                                           &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != 0 else { return 0 }
        defer { IOObjectRelease(entry) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanaged?.takeRetainedValue() as? [String: Any],
              let idle = (props["HIDIdleTime"] as? NSNumber)?.uint64Value else { return 0 }
        return Int(idle / 1_000_000_000)
    }
}
