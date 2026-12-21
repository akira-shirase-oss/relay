import LocalAuthentication
import SwiftUI

@main
struct RelayPhoneApp: App {
    @State private var client = RemoteClient()
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                if client.pairing == nil { PairView() } else { SessionsView() }
                if lock.locked { LockView() }
            }
            .environment(client)
            .environment(lock)
            .tint(Theme.accent)
            .onChange(of: phase) { _, next in
                switch next {
                case .active:
                    lock.unlockIfNeeded()
                    client.connect()
                case .background:
                    lock.wentAway()
                    client.disconnect()
                default: break
                }
            }
        }
    }
}

/// Face ID (or the passcode) before the app shows anything, at launch and
/// after a minute away. Anyone holding the unlocked app can run commands on
/// the Mac, so it is on by default.
@MainActor
@Observable
final class AppLock {
    var enabled: Bool = UserDefaults.standard.object(forKey: "lockEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "lockEnabled") }
    }
    private(set) var locked: Bool
    @ObservationIgnored private var awaySince: Date?
    @ObservationIgnored private var asking = false

    init() {
        locked = UserDefaults.standard.object(forKey: "lockEnabled") as? Bool ?? true
        #if DEBUG
        if ProcessInfo.processInfo.environment["RELAY_TEST_NO_LOCK"] == "1" { enabled = false; locked = false }
        #endif
    }

    func wentAway() { awaySince = Date() }

    func unlockIfNeeded() {
        if let since = awaySince, Date().timeIntervalSince(since) > 60, enabled { locked = true }
        awaySince = nil
        if locked { unlock() }
    }

    func unlock() {
        guard enabled else { locked = false; return }
        guard !asking else { return }
        asking = true
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on the phone: nothing to check with.
            asking = false; locked = false; return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Relay to control your Mac") { ok, _ in
            Task { @MainActor in
                self.asking = false
                if ok { self.locked = false }
            }
        }
    }
}

struct LockView: View {
    @Environment(AppLock.self) private var lock
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Relay is locked").font(.headline)
            Button("Unlock") { lock.unlock() }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

enum Theme {
    static let accent = Color(red: 0.18, green: 0.47, blue: 0.95)
    static func color(for state: String) -> Color {
        switch state {
        case "waiting": .orange
        case "working": Theme.accent
        case "running": .teal
        case "exited": .secondary
        default: .green
        }
    }
    static func label(for state: String) -> String {
        ["waiting": "Needs you", "working": "Working", "done": "Done", "running": "Running", "idle": "Idle", "exited": "Exited"][state] ?? state
    }
}
