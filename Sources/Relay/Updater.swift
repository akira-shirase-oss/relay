import AppKit
import Observation
import RelayCore

/// Checks GitHub for a newer signed release and installs it.
@MainActor
@Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Updates.Release)
        case installing(String)
        case failed(String)
    }

    static let shared = Updater()
    private(set) var state: State = .idle
    @ObservationIgnored private var timer: Timer?
    /// Set while installing so the quit confirmation is skipped.
    @ObservationIgnored private(set) var isRestartingForUpdate = false

    var checksAutomatically: Bool {
        get { !AppDefaults.isTestRun && (AppDefaults.shared.object(forKey: "checkForUpdates") as? Bool ?? true) }
        set { AppDefaults.shared.set(newValue, forKey: "checkForUpdates"); schedule() }
    }

    var current: SemanticVersion { SemanticVersion(RelayVersion.current) ?? SemanticVersion("0.0.0")! }

    /// Checks shortly after launch, then every 6 hours.
    func schedule() {
        timer?.invalidate()
        guard checksAutomatically else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(userInitiated: false) }
        }
    }

    /// Automated update test: check now and install whatever is newer.
    func autoInstallForTesting(store: SessionStore) {
        guard ProcessInfo.processInfo.environment["RELAY_UPDATE_AUTOINSTALL"] == "1" else { return }
        check(userInitiated: false)
        Task {
            while state == .checking { try? await Task.sleep(for: .milliseconds(200)) }
            if case .available(let release) = state { install(release, store: store) }
        }
    }

    func check(userInitiated: Bool) {
        if case .installing = state { return }
        state = .checking
        Task {
            do {
                var request = URLRequest(url: Updates.latestReleaseURL, timeoutInterval: 20)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("Relay/\(RelayVersion.current)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let release = Updates.parseLatest(data) else {
                    // 404: no releases yet.
                    state = status == 404 ? .upToDate : .failed("GitHub answered \(status)")
                    if userInitiated { report() }
                    return
                }
                state = release.version > current ? .available(release) : .upToDate
            } catch {
                state = .failed(error.localizedDescription)
            }
            if userInitiated { report() }
        }
    }

    private func report() {
        let alert = NSAlert()
        switch state {
        case .upToDate:
            alert.messageText = "Relay is up to date"
            alert.informativeText = "You have version \(current)."
        case .available(let release):
            alert.messageText = "Relay \(release.version) is available"
            alert.informativeText = "You have \(current). Use Install in the sidebar to update."
        case .failed(let message):
            alert.messageText = "Could not check for updates"
            alert.informativeText = message
        default:
            return
        }
        alert.runModal()
    }

    /// Download, verify the signature, swap the app, relaunch.
    func install(_ release: Updates.Release, store: SessionStore) {
        let running = store.runningCount
        let alert = NSAlert()
        alert.messageText = "Install Relay \(release.version) and restart?"
        alert.informativeText = (running > 0 ? "\(running) session(s) are running. " : "")
            + "Sessions come back after the restart; agents with Relay's hooks resume their conversations."
            + (release.notes.isEmpty ? "" : "\n\n" + String(release.notes.prefix(600)))
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        // Automated update tests skip the dialog; the signature check still applies.
        let automated = ProcessInfo.processInfo.environment["RELAY_UPDATE_AUTOINSTALL"] == "1"
        guard automated || alert.runModal() == .alertFirstButtonReturn else { return }

        state = .installing("Downloading…")
        Task {
            do {
                let zip = try await download(release.zipURL, limit: 200 << 20)
                let signature = String(decoding: try await download(release.signatureURL, limit: 4_096), as: UTF8.self)
                state = .installing("Verifying…")
                guard Updates.verify(zip, signature: signature) else {
                    throw WorkflowError("The download's signature does not match Relay's key. Nothing was installed.")
                }
                state = .installing("Installing…")
                let target = Bundle.main.bundleURL
                let staged = try Self.stage(zip, expecting: release.version)
                store.saveArchive()
                try Self.swap(target: target, with: staged)
                isRestartingForUpdate = true
                Self.relaunch(target)
                NSApp.terminate(nil)
            } catch {
                state = .failed("\(error)")
                let fail = NSAlert()
                fail.messageText = "The update was not installed"
                fail.informativeText = "\(error)"
                fail.runModal()
            }
        }
    }

    private func download(_ url: URL, limit: Int) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 120))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkflowError("Download failed: \(url.lastPathComponent)") }
        guard data.count <= limit else { throw WorkflowError("\(url.lastPathComponent) is unexpectedly large.") }
        return data
    }

    /// Unzips into a temporary folder and checks it is Relay at that version.
    nonisolated static func stage(_ zip: Data, expecting version: SemanticVersion) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let zipURL = dir.appendingPathComponent(Updates.zipName)
        try zip.write(to: zipURL)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, dir.path]
        try ditto.run()
        ditto.waitUntilExit()
        let app = dir.appendingPathComponent("Relay.app")
        guard ditto.terminationStatus == 0,
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              (info["CFBundleShortVersionString"] as? String).flatMap(SemanticVersion.init) == version else {
            throw WorkflowError("The downloaded app is not Relay \(version).")
        }
        return app
    }

    /// Replaces `target` with `staged`; puts the old app back on failure.
    nonisolated static func swap(target: URL, with staged: URL) throws {
        let fm = FileManager.default
        let backup = target.deletingLastPathComponent().appendingPathComponent(".Relay-previous-\(UUID().uuidString).app")
        try fm.moveItem(at: target, to: backup)
        do {
            try fm.moveItem(at: staged, to: target)
        } catch {
            try? fm.moveItem(at: backup, to: target)
            throw error
        }
        try? fm.removeItem(at: backup)
    }

    nonisolated static func relaunch(_ app: URL) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to exit, then open the new app.
        // Carry RELAY_* settings (test runs, custom sockets) to the new app.
        let env = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("RELAY_") && $0.key != "RELAY_UPDATE_AUTOINSTALL" }
        let envArgs = env.map { "--env \(SSH.quote("\($0.key)=\($0.value)"))" }.joined(separator: " ")
        shell.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \(envArgs) \"$0\"", app.path]
        try? shell.run()
    }
}
