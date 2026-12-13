import SwiftUI
import NearbyShareCore

struct MenuBarView: View {
    @ObservedObject var coordinator: TransferCoordinator
    @Environment(\.openWindow) private var openWindow
    @State private var showQR = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "wave.3.right.circle.fill")
                    .foregroundStyle(.blue)
                Text("Nearby Share")
                    .font(.headline)
                Spacer()
                Toggle("", isOn: $coordinator.isDiscoverable)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            Text(coordinator.quickShareStatus)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Send Files...") {
                    coordinator.chooseFilesToStage()
                    openMainWindow()
                }
                Button(showQR ? "Hide QR" : "Show QR") {
                    showQR.toggle()
                }
                Button("Open App") {
                    openMainWindow()
                }
            }

            if showQR, let img = QRCodeGenerator.generateImage(from: coordinator.bridgeURLString, size: 170) {
                VStack(spacing: 6) {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 170, height: 170)
                        .padding(8)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("Scan with Samsung Camera")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }

            if !coordinator.activeTransfers.isEmpty {
                Divider()
                ForEach(coordinator.activeTransfers.prefix(2)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(item.direction.rawValue): \(item.title)")
                            .font(.caption.bold())
                            .lineLimit(1)
                        ProgressView(value: item.fractionCompleted)
                    }
                }
            }

            if !coordinator.history.isEmpty {
                Divider()
                Text("Recent")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ForEach(coordinator.history.prefix(3)) { entry in
                    HStack {
                        Text(entry.title)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        if let url = entry.fileURL {
                            Button("Reveal") {
                                coordinator.openInFinder(url: url)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Spacer()
                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}
