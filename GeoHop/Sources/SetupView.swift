import SwiftUI
import UniformTypeIdentifiers

struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var pairing = PairingService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showImporter = false
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    if model.isPaired {
                        Label("Paired (\(model.pairedDeviceName ?? "this iPhone"))", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("Not paired yet", systemImage: "xmark.seal")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    step(1, "Turn on Developer Mode: Settings › Privacy & Security › Developer Mode. The iPhone restarts; confirm “Turn On” afterwards.")
                    step(2, "Connect to Wi-Fi (any Wi-Fi works, it doesn't need internet).")
                    step(3, "Open LocalDevVPN and connect it (the same VPN you use for SideStore).")
                } header: {
                    Text("Before you start")
                }

                Section {
                    pairingContent
                } header: {
                    Text("Pair this iPhone (one time)")
                } footer: {
                    Text("Pairing creates a file that lets GeoHop use your iPhone's built-in developer location feature. It stays on this phone.")
                }

                Section("Other options") {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import a pairing file instead", systemImage: "doc.badge.plus")
                    }
                    if model.isPaired {
                        Button(role: .destructive) {
                            confirmForget = true
                        } label: {
                            Label("Forget pairing", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.propertyList, .xml, .data, .item]) { result in
                if case .success(let url) = result {
                    model.importPairingFile(from: url)
                }
            }
            .confirmationDialog("Forget the pairing? You'll need to pair again to use GeoHop.",
                                isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget pairing", role: .destructive) { model.forgetPairing() }
            }
        }
    }

    @ViewBuilder
    private var pairingContent: some View {
        switch pairing.phase {
        case .idle:
            Button {
                pairing.start { data, name in
                    model.savePairing(data, deviceName: name)
                }
            } label: {
                Label(model.isPaired ? "Pair again" : "Start pairing", systemImage: "link")
            }

        case .waiting(let hostName):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ProgressView()
                    Text("Waiting for Settings…").bold()
                }
                Text("If iOS asks, allow GeoHop to find devices on your local network and to send notifications.")
                step(1, "Leave GeoHop open in the background and go to Settings.")
                step(2, "Privacy & Security › Developer Mode.")
                step(3, "Tap “Pair with \(hostName)”.")
                step(4, "A code appears here and as a notification. Type it in Settings.")
            }
            Button("Cancel", role: .cancel) { pairing.cancel() }

        case .code(let code, let hostName):
            VStack(spacing: 8) {
                Text("Type this code in Settings")
                Text(code)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                Text("Settings › Privacy & Security › Developer Mode › Pair with \(hostName)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            Button("Cancel", role: .cancel) { pairing.cancel() }

        case .success(let name):
            Label("Paired with \(name). You're ready!", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Button("Done") {
                pairing.reset()
                dismiss()
            }

        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Button("Try again") { pairing.reset() }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").bold().monospacedDigit()
            Text(text)
        }
    }
}
