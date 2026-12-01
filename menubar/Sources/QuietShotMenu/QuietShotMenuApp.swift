import AppKit

/// Synchronous NSStatusItem publication matters: readiness must follow the
/// visible label assignment, not precede a deferred SwiftUI rendering pass.
@main
struct QuietShotMenuApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var state: QueueState!
    private var pause: PauseController!
    private var timer: Timer?
    private var approvalError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        state = QueueState()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUIETSHOT_LEASE_DIR"] ?? "/tmp/quietshot-lease")
        pause = PauseController(directory: directory, registrar: CarbonPauseRegistrar()) { [weak self] label in
            guard let self else { return }
            self.item.button?.title = label.isEmpty ? self.queueTitle : label
            self.item.button?.displayIfNeeded()
        }
        refresh()
        // Common modes continue readiness even while the menu is open.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
    }
    private var queueTitle: String {
        let prefix = state.paused ? "⏸" : "⌛"
        return state.waiters.isEmpty ? prefix : "\(prefix) \(state.waiters.count)"
    }
    private func refresh() {
        state.refresh(); pause.refresh()
        if pause.title.isEmpty { item.button?.title = queueTitle }
    }
    func applicationWillTerminate(_ notification: Notification) { timer?.invalidate(); pause?.shutdown() }
    func menuWillOpen(_ menu: NSMenu) {
        refresh(); menu.removeAllItems()
        func line(_ title: String, action: Selector? = nil, object: Any? = nil) {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
            row.target = self; row.representedObject = object; row.isEnabled = action != nil
            menu.addItem(row)
        }
        if !pause.title.isEmpty {
            line(pause.title, action: pause.title.hasSuffix(": Pause") ? #selector(stopActive) : nil)
            if !pause.detail.isEmpty { line(pause.detail) }
            menu.addItem(.separator())
        }
        line(state.paused ? "Waiting paused — new jobs cannot take the screen" : "Waiting for idle: \(state.waiters.count)")
        line(state.paused ? "Resume idle-queue (new runs only)" : "Pause idle-queue", action: #selector(toggleQueue))
        menu.addItem(.separator())
        for waiter in state.waiters {
            line("\(waiter.label.isEmpty ? waiter.owner : waiter.label) · needs \(waiter.idleRequired)s quiet · waiting \(waiter.waitingSeconds)s (\(waiter.reason))")
            if !state.paused, state.holder == nil, waiter.reason == "idle", waiter.idleRequired > 0, !waiter.token.isEmpty {
                line("Process in 1 second (ignore idle) — \(waiter.label.isEmpty ? waiter.owner : waiter.label)",
                     action: #selector(expedite(_:)), object: waiter)
            }
        }
        if let approvalError { line("Approval failed: \(approvalError)") }
        menu.addItem(.separator())
        line(state.idleSeconds == 0 ? "Keyboard: in use right now" : "Keyboard: quiet for \(state.idleSeconds)s")
        if let holder = state.holder {
            line("Screen: \(holder.owner)\(holder.label.isEmpty ? "" : " — \(holder.label)") · \(holder.secondsLeft)s left")
        } else { line("Screen: free") }
        menu.addItem(.separator())
        line("Quit QuietShotMenu", action: #selector(quit))
    }
    @objc private func stopActive() { pause.requestPause() }
    @objc private func toggleQueue() { state.setPaused(!state.paused); refresh() }
    @objc private func expedite(_ sender: NSMenuItem) {
        guard let waiter = sender.representedObject as? Waiter else { return }
        do { try state.expedite(waiter); approvalError = nil }
        catch { approvalError = error.localizedDescription }
        refresh()
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
