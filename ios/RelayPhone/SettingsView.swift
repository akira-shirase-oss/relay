import SwiftUI

struct SettingsView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false

    var body: some View {
        @Bindable var lock = lock
        NavigationStack {
            Form {
                Section("Mac") {
                    LabeledContent("Name", value: client.host)
                    LabeledContent("Pairing code", value: client.pairing?.fingerprint ?? "–")
                    LabeledContent("Relay server", value: client.pairing?.server.host() ?? "–")
                    LabeledContent("Full Control", value: client.fullControl ? "On" : "Off")
                }
                Section {
                    Toggle("Require Face ID", isOn: $lock.enabled)
                } footer: {
                    Text("Asked when Relay opens and after a minute away. With Full Control on, this app can run anything on your Mac.")
                }
                Section {
                    Button("Unpair This Phone", role: .destructive) { confirmUnpair = true }
                } footer: {
                    Text("Check that the pairing code matches the one on your Mac. If you lose this phone, choose Unpair All Phones on the Mac.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Unpair this phone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { client.unpair(); dismiss() }
            }
        }
    }
}
