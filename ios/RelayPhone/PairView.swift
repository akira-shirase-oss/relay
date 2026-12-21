import RemoteKit
import SwiftUI
import VisionKit

/// First run: scan the QR code from Relay ▸ Settings ▸ Remote Control.
struct PairView: View {
    @Environment(RemoteClient.self) private var client
    @State private var scanning = false
    @State private var link = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Image("Logo").resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                Text("Control your Mac's Relay from here").font(.title2.bold())
                Text("On your Mac, open Relay ▸ Settings ▸ Remote Control, turn it on and choose Pair a Phone. Then scan the code.")
                    .foregroundStyle(.secondary)
                Button {
                    scanning = true
                } label: {
                    Label("Scan Pairing Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!(DataScannerViewController.isSupported && DataScannerViewController.isAvailable))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Or paste the link (Copy Link on the Mac)").font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        TextField("https://…/remote/#1.…", text: $link)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        Button("Pair") { pair(link) }.disabled(link.isEmpty)
                    }
                }
                if let error { Text(error).foregroundStyle(.orange).font(.footnote) }
                Spacer()
                Text("Messages are end-to-end encrypted. The relay server sees only random topic names and scrambled data, and your Mac opens no port.")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(24)
            .sheet(isPresented: $scanning) {
                QRScanner { code in
                    scanning = false
                    pair(code)
                }
                .ignoresSafeArea()
            }
        }
    }

    private func pair(_ text: String) {
        error = client.pair(with: text) ? nil : "That isn't a Relay pairing code."
    }
}

/// VisionKit's live scanner, reporting the first QR code it reads.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        var done = false
        init(_ found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let text = code.payloadStringValue, RemotePairing.parse(text) != nil else { continue }
                done = true
                scanner.stopScanning()
                found(text)
            }
        }
    }
}
