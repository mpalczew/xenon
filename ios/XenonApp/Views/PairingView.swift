import SwiftUI
import VisionKit
import XenonClient

struct PairingView: View {
    let hasExistingHosts: Bool
    let onPair: (PairingTarget) async throws -> Void

    @State private var hostInput = ""
    @State private var codeInput = ""
    @State private var showScanner = false
    @State private var isPairing = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(Color.accentColor)
                    Text("Connect to Xenon")
                        .font(.title2.bold())
                    Text("Run Connect Phone (Ctrl+Shift+M) on your computer over Tailscale.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 24)

                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isPairing)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Or enter manually")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)

                    TextField("Tailscale host (e.g. desktop.ts.net:17890)", text: $hostInput)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField("6-digit pairing code", text: $codeInput)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)

                    Button {
                        submitManual()
                    } label: {
                        if isPairing {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Pair Computer").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isPairing || hostInput.trimmingCharacters(in: .whitespaces).isEmpty || codeInput.filter(\.isNumber).count < 6)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showScanner) {
            QRScannerSheet { payload in
                showScanner = false
                submitQR(payload)
            }
        }
    }

    private func submitQR(_ payload: String) {
        errorMessage = nil
        do {
            let target = try PairingTarget.parse(qrOrCode: payload)
            runPair(target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitManual() {
        errorMessage = nil
        do {
            let target = try PairingTarget.parse(qrOrCode: codeInput, manualHost: hostInput)
            runPair(target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runPair(_ target: PairingTarget) {
        isPairing = true
        Task {
            defer { isPairing = false }
            do {
                try await onPair(target)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct QRScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRScannerRepresentable(onScanned: onScanned)
                .ignoresSafeArea()
                .navigationTitle("Scan Xenon QR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScanned: onScanned) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScanned: (String) -> Void
        private var didScan = false

        init(onScanned: @escaping (String) -> Void) { self.onScanned = onScanned }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !didScan else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let payload = code.payloadStringValue {
                    didScan = true
                    dataScanner.stopScanning()
                    onScanned(payload)
                    return
                }
            }
        }
    }
}
