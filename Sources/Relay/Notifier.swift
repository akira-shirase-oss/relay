import AppKit
import UserNotifications

/// Posts macOS notifications; clicking one opens its session.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var onOpenSession: ((UUID) -> Void)?
    private var authorized: Bool?

    /// Notifications need a real app bundle (not `swift run`).
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, !isSnapshotRun else { return nil }
        return UNUserNotificationCenter.current()
    }
    private let isSnapshotRun = ProcessInfo.processInfo.environment["RELAY_SNAPSHOT_DIR"] != nil

    func setUp() {
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.authorized = granted }
        }
    }

    func post(title: String, body: String, sessionID: UUID?) {
        guard let center else {
            if !isSnapshotRun { NSApp.requestUserAttention(.informationalRequest) }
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
