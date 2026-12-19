import AppKit
import Security
import RelayCore

/// Sends Relay's notifications to the user's phone through ntfy, when the
/// user turned it on in Settings (PRD 6). The topic URL lives in the Keychain.
@MainActor
final class PhoneSender {
    static let shared = PhoneSender()
    private let service = "io.github.akira-shirase-oss.relay.ntfy"

    var enabled: Bool {
        get { !AppDefaults.isTestRun && AppDefaults.shared.bool(forKey: "phoneEnabled") }
        set { AppDefaults.shared.set(newValue, forKey: "phoneEnabled") }
    }
    /// Only when the Mac has been idle for 5 minutes or more.
    var onlyWhenAway: Bool {
        get { AppDefaults.shared.object(forKey: "phoneOnlyWhenAway") as? Bool ?? true }
        set { AppDefaults.shared.set(newValue, forKey: "phoneOnlyWhenAway") }
    }
    var quietHours: QuietHours? {
        get { (AppDefaults.shared.data(forKey: "phoneQuiet")).flatMap { try? JSONDecoder().decode(QuietHours.self, from: $0) } }
        set { AppDefaults.shared.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "phoneQuiet") }
    }

    // MARK: Keychain

    var topic: String? {
        get {
            var query = baseQuery
            query[kSecReturnData as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        set {
            SecItemDelete(baseQuery as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var add = baseQuery
            add[kSecValueData as String] = Data(newValue.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "topic"]
    }

    // MARK: Sending

    /// Forwards a notification if the user's rules allow it.
    func forward(title: String, session: String, urgent: Bool) {
        // Automated tests send to a local listener instead of the Keychain topic.
        if AppDefaults.isTestRun, let test = ProcessInfo.processInfo.environment["RELAY_TEST_PHONE_TOPIC"],
           let url = PhoneNotifications.validTopic(test) {
            return send(url: url, title: title, session: session, urgent: urgent)
        }
        guard enabled, let raw = topic, let url = PhoneNotifications.validTopic(raw) else { return }
        if let quiet = quietHours, quiet.contains(Date()) { return }
        if onlyWhenAway, Self.idleSeconds < 300 { return }
        send(url: url, title: title, session: session, urgent: urgent)
    }

    /// Settings ▸ Send Test.
    func sendTest(completion: @escaping @MainActor (String) -> Void) {
        guard let raw = topic, let url = PhoneNotifications.validTopic(raw) else {
            return completion("Enter an https ntfy topic URL first.")
        }
        send(url: url, title: "Relay test notification", session: "test", urgent: false, completion: completion)
    }

    private func send(url: URL, title: String, session: String, urgent: Bool,
                      completion: (@MainActor (String) -> Void)? = nil) {
        // Tapping it opens Remote Control (the page keeps the key; the link has none).
        let click = RemoteLink.shared.enabled && RemoteLink.shared.pairing != nil ? RemotePairing.pageURL : nil
        let request = PhoneNotifications.request(topic: url, title: title, session: session, urgent: urgent, click: click)
        Task {
            let result: String
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                result = (200..<300).contains(code) ? "Sent. Check your phone." : "The server answered \(code)."
            } catch {
                result = "Could not send: \(error.localizedDescription)"
            }
            completion?(result)
        }
    }

    /// Seconds since the last keyboard or mouse input on this Mac.
    static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}
