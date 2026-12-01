import Foundation

struct PauseKeyMapping: Equatable {
    let keyCode: UInt32
    let layout: Data
}

protocol PauseKeyRegistrar: AnyObject {
    func resolve(_ key: String) throws -> PauseKeyMapping
    func register(_ mapping: PauseKeyMapping, pressed: @escaping () -> Void) throws
    func unregister()
}

/// Main-thread controller. It never observes ordinary keyboard events. All disk
/// grant-scoped decisions share the shell's mkdir mutex. Human queue decisions
/// use the independent durable pause flag, just like QueueState.setPaused.
final class PauseController {
    let directory: URL
    let registrar: PauseKeyRegistrar
    private let now: () -> Int
    private let display: (String) -> Void
    private let registration = UUID().uuidString
    private var active: Grant?
    private var mapping: PauseKeyMapping?
    private var failedGeneration: String?
    private var pending: Grant?
    private(set) var title = ""
    private(set) var detail = ""

    private struct Grant: Equatable {
        let owner: String
        let generation: String
        let key: String
    }

    init(directory: URL, registrar: PauseKeyRegistrar,
         now: @escaping () -> Int = { Int(Date().timeIntervalSince1970) },
         display: @escaping (String) -> Void) {
        self.directory = directory; self.registrar = registrar
        self.now = now; self.display = display
    }

    private func path(_ name: String) -> URL { directory.appendingPathComponent(name) }
    private func fields(_ name: String) -> [String: String] {
        guard let text = try? String(contentsOf: path(name), encoding: .utf8) else { return [:] }
        return text.split(separator: "\n").reduce(into: [:]) { result, line in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { result[String(parts[0])] = String(parts[1]) }
        }
    }
    private func grant() -> Grant? {
        let f = fields("screen/meta")
        guard let owner = f["owner"], !owner.isEmpty, let generation = f["generation"], !generation.isEmpty,
              let key = f["interrupt_key"], ["ü", "ä", "ö"].contains(key),
              f["input_plan"] == "ascii-closed-v1", (Int(f["expires"] ?? "") ?? 0) > now() else { return nil }
        return Grant(owner: owner, generation: generation, key: key)
    }
    private func isInterrupted(_ grant: Grant) -> Bool {
        let f = fields("screen/interrupt")
        return f["owner"] == grant.owner && f["generation"] == grant.generation
    }
    private func show(_ text: String, detail: String = "") {
        title = text; self.detail = detail; display(text)
    }
    private func locked(_ body: () throws -> Void) rethrows {
        // Never block the menu's event loop behind a busy shell. With no refresh,
        // ready expires; producers fail closed rather than remaining unprotected.
        guard mkdir(path(".mutex").path, 0o700) == 0 else { return }
        defer { try? FileManager.default.removeItem(at: path(".mutex")) }
        try? "\(now())\n".write(to: path(".mutex/at"), atomically: true, encoding: .utf8)
        try body()
    }
    private func removeReady() {
        if fields("screen/ready")["registrar"] == registration {
            try? FileManager.default.removeItem(at: path("screen/ready"))
        }
    }
    private func disarm() {
        registrar.unregister(); mapping = nil; active = nil; removeReady()
    }

    func refresh() {
        if active != nil, active != grant() {
            // Local unregistration needs no filesystem lock. A missing root,
            // expired/replaced grant or stuck mutex must not retain the old key.
            registrar.unregister(); active = nil; mapping = nil; pending = nil
            show("")
        }
        if let pending { pressed(pending); if self.pending != nil { return } }
        locked {
            guard let current = grant() else { disarm(); show(""); return }
            if isInterrupted(current) { disarm(); show("Stopping…", detail: "Cooperative stop requested; waiting for owned cleanup."); return }
            if failedGeneration == current.generation { show("Pause unavailable", detail: detail); return }
            do {
                let resolved = try registrar.resolve(current.key)
                if active == current, mapping != resolved {
                    throw NSError(domain: "Keyboard layout changed; new run required", code: 1)
                }
                if active != current {
                    disarm()
                    try registrar.register(resolved) { [weak self] in self?.pressed(current) }
                    active = current; mapping = resolved
                }
                // NSStatusItem's button title is updated synchronously by display.
                // Only then may the child observe this generation's readiness.
                show(current.key.uppercased() + ": Pause")
                let body = "owner=\(current.owner)\ngeneration=\(current.generation)\nkey=\(current.key)\nregistrar=\(registration)\nexpires=\(min(now() + 3, Int(fields("screen/meta")["expires"] ?? "0") ?? 0))\n"
                try body.write(to: path("screen/ready"), atomically: true, encoding: .utf8)
            } catch {
                failedGeneration = current.generation
                disarm()
                show("Pause unavailable", detail: error.localizedDescription)
            }
        }
    }

    private func pressed(_ expected: Grant) {
        // Only a callback delivered for the current registration/grant can accept
        // a human queue decision. Acceptance durably pauses admission BEFORE any
        // mutex wait: screen cleanup/reap cannot erase this independent flag.
        guard active == expected, grant() == expected else {
            if pending == expected { pending = nil }
            return
        }
        do {
            if pending != expected {
                try "by=menu hotkey\nsince=\(now())\n".write(to: path("paused"), atomically: true, encoding: .utf8)
                pending = expected
            }
            // Never replay the queue decision on retry or duplicate delivery:
            // a deliberate later Resume must win, even while this grant stops.
            show("Requesting stop…", detail: "Queue pause accepted; waiting for this run to stop.")
            try locked {
                guard grant() == expected, !isInterrupted(expected) else { pending = nil; return }
                // Only the per-run request needs the grant mutex. Losing this
                // grant retires pending, not the already accepted queue pause.
                let body = "owner=\(expected.owner)\ngeneration=\(expected.generation)\nexpires=\(fields("screen/meta")["expires"] ?? "0")\nreason=human\n"
                try body.write(to: path("screen/interrupt"), atomically: true, encoding: .utf8)
                pending = nil
                disarm()
                show("Stopping…", detail: "Cooperative stop requested; waiting for owned cleanup.")
            }
        } catch {
            pending = nil
            disarm(); show("Pause unavailable", detail: "Stop request failed: \(error)")
        }
    }

    func requestPause() { if let active { pressed(active) } }
    func shutdown() { locked { disarm(); show("") } }
}
