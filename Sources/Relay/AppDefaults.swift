import Foundation

/// Relay's saved settings (folders, recent directories, font size).
///
/// Automated runs (the snapshot tour, or RELAY_TEST_MODE=1) use a separate,
/// emptied-at-launch domain so they never touch the user's folders or recents.
enum AppDefaults {
    static let isTestRun: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["RELAY_SNAPSHOT_DIR"] != nil || env["RELAY_TEST_MODE"] == "1"
    }()

    nonisolated(unsafe) static let shared: UserDefaults = {
        guard isTestRun else { return .standard }
        let suite = "io.github.akira-shirase-oss.relay.test"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }()
}
