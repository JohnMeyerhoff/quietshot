import AppKit
import SwiftUI

/// A menu-bar readout of the screen lease: how many agents are waiting for you
/// to stop typing, and a switch to tell them "not now".
///
/// Runs as an accessory app — no Dock icon, no window. `swift run` starts
/// it; quitting is a menu item.
@main
struct QuietShotMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = QueueState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(state: state)
        } label: {
            // The label is the whole point: it has to be readable out of the
            // corner of an eye, so it is a count and nothing else. An icon
            // alone would say "something is going on" and not "three agents
            // are waiting for you to stop typing".
            if state.paused {
                Image(systemName: "pause.circle.fill")
                if !state.waiters.isEmpty { Text(verbatim: "\(state.waiters.count)") }
            } else if state.waiters.isEmpty {
                Image(systemName: "hourglass")
            } else {
                Image(systemName: "hourglass.circle.fill")
                Text(verbatim: "\(state.waiters.count)")
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Accessory, not regular: a status-bar utility with no window has no
        // business owning a Dock tile or stealing focus — which would be an
        // irony, given what it is for.
        NSApp.setActivationPolicy(.accessory)
    }
}

struct MenuContent: View {
    let state: QueueState
    @State private var approvalError: String?

    var body: some View {
        if state.paused {
            Text("Waiting paused — nothing will take the screen")
            Button("Resume idle-queue") { state.setPaused(false) }
        } else if state.waiters.isEmpty {
            Text("Nothing is waiting for the screen")
            Button("Pause idle-queue") { state.setPaused(true) }
        } else {
            Text("Currently waiting for idle: \(state.waiters.count)")
            Button("Pause idle-queue") { state.setPaused(true) }
        }

        Divider()

        ForEach(state.waiters) { waiter in
            Text(describe(waiter))
            if !state.paused, state.holder == nil, waiter.reason == "idle",
               waiter.idleRequired > 0, !waiter.token.isEmpty {
                Button("Process in 1 second (ignore idle) — \(waiter.label.isEmpty ? waiter.owner : waiter.label)") {
                    do {
                        try state.expedite(waiter)
                        approvalError = nil
                    } catch {
                        approvalError = error.localizedDescription
                    }
                }
            }
        }
        if !state.waiters.isEmpty { Divider() }
        if let approvalError { Text("Approval failed: \(approvalError)") }

        Text(idleLine)
        if let holder = state.holder {
            Text("Screen: \(holder.owner)\(holder.label.isEmpty ? "" : " — \(holder.label)") · \(holder.secondsLeft)s left")
        } else {
            Text("Screen: free")
        }

        Divider()
        Button("Quit QuietShotMenu") { NSApp.terminate(nil) }
    }

    private var idleLine: String {
        let s = state.idleSeconds
        return s == 0 ? "Keyboard: in use right now" : "Keyboard: quiet for \(s)s"
    }

    private func describe(_ w: Waiter) -> String {
        var line = w.label.isEmpty ? w.owner : w.label
        if w.idleRequired > 0 {
            line += " · needs \(w.idleRequired)s quiet"
        }
        line += " · waiting \(formatted(w.waitingSeconds))"
        if w.reason.hasPrefix("held by") {
            line += " (\(w.reason))"
        }
        return line
    }

    private func formatted(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}
