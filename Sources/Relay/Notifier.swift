import AppKit
import Security
import UserNotifications

/// Posts macOS notifications; clicking one opens its session.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var onOpenSession: ((UUID) -> Void)?
    /// The session's name for phone messages.
    var sessionTitle: ((UUID?) -> String?)?
    private var authorized: Bool?

    /// Notifications need a real app bundle (not `swift run`).
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, !isSnapshotRun else { return nil }
        return UNUserNotificationCenter.current()
    }
    /// Off in the snapshot tour and in automated tests (RELAY_NO_NOTIFICATIONS=1).
    private let isSnapshotRun = ProcessInfo.processInfo.environment["RELAY_SNAPSHOT_DIR"] != nil
        || ProcessInfo.processInfo.environment["RELAY_NO_NOTIFICATIONS"] == "1" || AppDefaults.isTestRun

    func setUp() {
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            NSLog("Relay: notification permission granted=\(granted) error=\(String(describing: error))")
            Task { @MainActor in self.authorized = granted }
        }
    }

    /// "Allowed", "Denied in System Settings", "Not asked yet"… for Settings.
    func permissionStatus() async -> String {
        guard let center else { return "Unavailable (not running as an app bundle)" }
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied, authorized == false, Self.isSelfSigned {
            return "Refused by macOS (Relay is self-signed): using script notifications instead"
        }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return settings.alertSetting == .enabled ? "Allowed" : "Allowed, but banners are off in System Settings"
        case .denied: return "Denied in System Settings"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    /// True when Relay is ad-hoc signed (no developer certificate).
    static var isSelfSigned: Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return true }
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let dict = info as? [String: Any]
        return dict?[kSecCodeInfoTeamIdentifier as String] == nil
    }

    /// Settings ▸ Send Test Notification.
    func sendTest() {
        setUp()
        guard let center, authorized != false else {
            postFallback(title: "Relay test notification", body: "Agents' notifications will look like this.")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Relay test notification"
        content.body = "Agents' notifications will look like this."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "relay-test", content: content, trigger: nil)) { error in
            NSLog("Relay: test notification error=\(String(describing: error))")
        }
    }

    /// macOS refuses notification permission to self-signed apps ("not
    /// allowed for this application"); then Relay shows them through the
    /// system's script notifications instead (labelled Script Editor).
    private func postFallback(title: String, body: String) {
        guard !isSnapshotRun else { return }
        func esc(_ s: String) -> String {
            String(s.prefix(200)).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let script = "display notification \"\(esc(body))\" with title \"Relay\" subtitle \"\(esc(title))\" sound name \"Glass\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    func post(title: String, body: String, sessionID: UUID?) {
        // Also to the phone, when the user turned that on (title only, no body text).
        if !isSnapshotRun || ProcessInfo.processInfo.environment["RELAY_TEST_PHONE_TOPIC"] != nil {
            PhoneSender.shared.forward(title: title, session: sessionTitle?(sessionID) ?? "Relay",
                                       urgent: title.localizedCaseInsensitiveContains("need") || title.localizedCaseInsensitiveContains("blocked"))
        }
        guard let center, authorized != false else {
            if !isSnapshotRun {
                NSApp.requestUserAttention(.informationalRequest)
                if Bundle.main.bundleIdentifier != nil { postFallback(title: title, body: body) }
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let sessionID { content.userInfo = ["session": sessionID.uuidString] }
        // One notification per session at a time: newer replaces older.
        let id = sessionID?.uuidString ?? UUID().uuidString
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// A silent notification, only when Relay is not the active app (when
    /// it is, the sidebar entry and its dot are enough).
    func postQuietly(title: String, sessionID: UUID) {
        guard !NSApp.isActive else { return }
        guard let center, authorized != false else { postFallback(title: title, body: ""); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.userInfo = ["session": sessionID.uuidString]
        center.add(UNNotificationRequest(identifier: sessionID.uuidString, content: content, trigger: nil))
    }

    func clear(sessionID: UUID) {
        center?.removeDeliveredNotifications(withIdentifiers: [sessionID.uuidString])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["session"] as? String).flatMap(UUID.init)
        await MainActor.run {
            NSApp.activate()
            if let id { self.onOpenSession?(id) }
        }
    }
}
