import SwiftUI
import UniformTypeIdentifiers
import NearbyShareCore

enum MainTab: String, CaseIterable, Identifiable {
    case quickShare = "Quick Share"
    case qrBridge = "Instant QR Bridge"
    case historySettings = "History & Settings"

    var id: String { rawValue }
}

struct MainView: View {
    @ObservedObject var coordinator: TransferCoordinator
    @State private var selectedTab: MainTab = .quickShare
    @State private var isDropTargeted = false
    @State private var textDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar
            Divider()

            if coordinator.usbBridgeActive, let device = coordinator.usbAndroidDevice {
                usbDirectBanner(device: device)
                Divider()
            }

            if let err = coordinator.bannerError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(err)
                        .font(.callout)
                    Spacer()
                    Button("Dismiss") { coordinator.bannerError = nil }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12))
            }

            if !coordinator.activeTransfers.isEmpty {
                activeTransfersSection
                Divider()
            }

            Picker("Mode", selection: $selectedTab) {
                ForEach(MainTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Group {
                switch selectedTab {
                case .quickShare:
                    quickShareTab
                case .qrBridge:
                    qrBridgeTab
                case .historySettings:
                    historyAndSettingsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $coordinator.pendingApproval) { request in
            IncomingApprovalSheet(request: request) { accepted in
                coordinator.resolvePendingApproval(accepted: accepted)
            }
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "wave.3.right.circle.fill")
                .font(.system(size: 26))
                .foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.deviceName)
                    .font(.headline)
                Text(coordinator.quickShareStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle(isOn: $coordinator.isDiscoverable) {
                Label(
                    coordinator.isDiscoverable ? "Visible to Quick Share" : "Hidden",
                    systemImage: coordinator.isDiscoverable ? "antenna.radiowaves.left.and.right" : "eye.slash"
                )
                .font(.callout)
            }
            .toggleStyle(.switch)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func usbDirectBanner(device: ADBConnectedDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "cable.connector.horizontal")
                .font(.title2)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("USB Direct Ready — \(device.displayName)")
                    .font(.callout.bold())
                Text("Bypasses Wi-Fi router isolation for full-speed bidirectional sharing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Open on Phone") {
                coordinator.openBridgeOnUSBPhone()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.green.opacity(0.12))
    }

    private var activeTransfersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(coordinator.activeTransfers) { item in
                HStack(spacing: 12) {
                    Image(systemName: item.direction == .inbound ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(item.direction == .inbound ? .green : .blue)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.title)
                                .font(.callout.bold())
                                .lineLimit(1)
                            Spacer()
                            if let pin = item.pinCode {
                                Text("PIN \(pin)")
                                    .font(.caption.monospaced().bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.15))
                                    .clipShape(Capsule())
                            }
                            Text(item.speedText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: item.fractionCompleted)
                        HStack {
                            Text(item.statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(FileDestinationResolver.formatByteCount(item.bytesCompleted)) / \(FileDestinationResolver.formatByteCount(item.totalBytes))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if item.direction == .outbound && item.engine == .quickShare {
                        Button("Cancel") {
                            coordinator.cancelOutboundTransfer(id: item.id)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var quickShareTab: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                dropZoneView

                HStack(spacing: 8) {
                    TextField("Share text or URL...", text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Add Text") {
                        coordinator.stageText(textDraft)
                        textDraft = ""
                    }
                    .disabled(textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Paste") {
                        coordinator.stageClipboardText()
                    }
                }

                HStack {
                    Text("Staged to Send (\(coordinator.stagedFiles.count + coordinator.stagedTexts.count))")
                        .font(.subheadline.bold())
                    Spacer()
                    if !coordinator.stagedFiles.isEmpty || !coordinator.stagedTexts.isEmpty {
                        Button("Clear All") { coordinator.clearStagedItems() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }

                List {
                    ForEach(coordinator.stagedFiles) { file in
                        HStack {
                            Image(systemName: "doc.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading) {
                                Text(file.displayName)
                                    .lineLimit(1)
                                Text(FileDestinationResolver.formatByteCount(file.size))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                coordinator.removeStagedFile(id: file.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ForEach(coordinator.stagedTexts) { txt in
                        HStack {
                            Image(systemName: "text.quote")
                                .foregroundStyle(.purple)
                            Text(txt.text)
                                .lineLimit(2)
                                .font(.callout)
                            Spacer()
                            Button {
                                coordinator.removeStagedText(id: txt.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(16)
            .frame(minWidth: 340)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nearby Quick Share Devices")
                            .font(.headline)
                        Text(coordinator.bleStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        coordinator.refreshScan()
                    } label: {
                        Label("Scan & Wake", systemImage: "arrow.clockwise")
                    }
                }

                if coordinator.discoveredDevices.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No Quick Share receivers found yet")
                            .font(.headline)
                        Text("Works with Android, Samsung One UI, Windows Quick Share & ChromeOS:\n1. Open Quick Share / Nearby Share on the receiving device.\n2. Set visibility to \"Everyone\".\n3. Or use Instant QR Bridge for any phone (Android & iOS) without changing settings.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                        Button("Open Instant QR Bridge") {
                            selectedTab = .qrBridge
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    List(coordinator.discoveredDevices) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.deviceType.systemSymbolName)
                                .font(.title2)
                                .foregroundStyle(.blue)
                                .frame(width: 34, height: 34)
                                .background(Color.blue.opacity(0.12))
                                .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name)
                                    .font(.headline)
                                Text("\(device.deviceType.label) • \(device.host):\(device.port)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Label(
                                    device.isContactsOnly
                                        ? "Contacts Only — set phone Quick Share to 'Everyone'"
                                        : "Quick Share Ready",
                                    systemImage: device.isContactsOnly ? "lock.fill" : "checkmark.circle.fill"
                                )
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(device.isContactsOnly ? .orange : .green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background((device.isContactsOnly ? Color.orange : Color.green).opacity(0.14))
                                .clipShape(Capsule())
                            }
                            Spacer()
                            Button("Send") {
                                coordinator.sendStagedItems(to: device)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(coordinator.stagedFiles.isEmpty && coordinator.stagedTexts.isEmpty)
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.inset)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(16)
            .frame(minWidth: 340)
        }
    }

    private var dropZoneView: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.up.doc.on.clipboard")
                .font(.system(size: 28))
                .foregroundStyle(isDropTargeted ? .blue : .secondary)
            Text("Drop files or folders here to share")
                .font(.callout.bold())
            Button("Choose Files or Folders...") {
                coordinator.chooseFilesToStage()
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                .foregroundStyle(isDropTargeted ? Color.blue : Color.secondary.opacity(0.35))
        )
        .background(isDropTargeted ? Color.blue.opacity(0.08) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var qrBridgeTab: some View {
        HStack(spacing: 24) {
            VStack(spacing: 14) {
                if let qrImage = QRCodeGenerator.generateImage(from: coordinator.bridgeURLString, size: 220) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 4)
                }

                Text("Scan with Any Phone Camera (Android & iOS)")
                    .font(.headline)
                Text("Works in both directions over local Wi-Fi — no app install needed on your phone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)

                HStack(spacing: 8) {
                    Button("Copy Link") {
                        coordinator.copyToClipboard(coordinator.bridgeURLString)
                    }
                    Button("New Security Token") {
                        coordinator.rotateBridgeToken()
                    }
                    Button("Check USB Phone") {
                        coordinator.refreshUSBBridge()
                    }
                }

                if coordinator.usbBridgeActive, let device = coordinator.usbAndroidDevice {
                    VStack(spacing: 6) {
                        Button("Open on \(device.displayName) via USB") {
                            coordinator.openBridgeOnUSBPhone()
                        }
                        .buttonStyle(.borderedProminent)
                        Text("USB URL: \(coordinator.usbBridgeURLString)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: 320)

            VStack(alignment: .leading, spacing: 12) {
                Text("Available for Download on Phone / Browser")
                    .font(.headline)
                dropZoneView

                HStack {
                    Text("Staged Files (\(coordinator.stagedFiles.count)) & Texts (\(coordinator.stagedTexts.count))")
                        .font(.subheadline.bold())
                    Spacer()
                    Button("Clear") { coordinator.clearStagedItems() }
                        .buttonStyle(.borderless)
                        .disabled(coordinator.stagedFiles.isEmpty && coordinator.stagedTexts.isEmpty)
                }

                List {
                    ForEach(coordinator.stagedFiles) { file in
                        HStack {
                            Image(systemName: "arrow.down.doc.fill")
                                .foregroundStyle(.green)
                            Text(file.displayName)
                                .lineLimit(1)
                            Spacer()
                            Text(FileDestinationResolver.formatByteCount(file.size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button {
                                coordinator.removeStagedFile(id: file.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ForEach(coordinator.stagedTexts) { txt in
                        HStack {
                            Image(systemName: "text.bubble")
                                .foregroundStyle(.purple)
                            Text(txt.text)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                coordinator.removeStagedText(id: txt.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Text("URL: \(coordinator.bridgeURLString)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
            }
        }
        .padding(20)
    }

    private var historyAndSettingsTab: some View {
        VStack(spacing: 16) {
            GroupBox("Preferences") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Mac Name:")
                            .frame(width: 130, alignment: .trailing)
                        TextField("Device Name", text: $coordinator.deviceName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 280)
                    }
                    HStack {
                        Text("Save Files To:")
                            .frame(width: 130, alignment: .trailing)
                        Text(coordinator.destinationDirectory.path)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Change...") {
                            coordinator.chooseDestinationDirectory()
                        }
                    }
                    HStack {
                        Text("Quick Share Prompt:")
                            .frame(width: 130, alignment: .trailing)
                        Toggle("Auto-accept incoming Quick Share transfers without PIN prompt", isOn: $coordinator.autoAcceptQuickShare)
                    }
                }
                .padding(8)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Transfer History")
                    .font(.headline)
                if coordinator.history.isEmpty {
                    VStack {
                        Spacer()
                        Text("No completed transfers yet.")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    List(coordinator.history) { entry in
                        HStack(spacing: 12) {
                            Image(systemName: entry.direction == .inbound ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                                .foregroundStyle(entry.direction == .inbound ? .green : .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.callout.bold())
                                    .lineLimit(1)
                                Text("\(entry.subtitle) • \(FileDestinationResolver.formatByteCount(entry.byteCount))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let url = entry.fileURL {
                                Button("Show in Finder") {
                                    coordinator.openInFinder(url: url)
                                }
                                Button("Open") {
                                    coordinator.openItem(url: url)
                                }
                            } else if let text = entry.textContent {
                                Button("Copy") {
                                    coordinator.copyToClipboard(text)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.inset)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(20)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        coordinator.stageURLs([url])
                    }
                } else if let url = item as? URL {
                    Task { @MainActor in
                        coordinator.stageURLs([url])
                    }
                }
            }
        }
        return matched
    }
}

struct IncomingApprovalSheet: View {
    let request: QuickShareApprovalRequest
    let onDecision: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: request.peerDeviceType.systemSymbolName)
                .font(.system(size: 38))
                .foregroundStyle(.blue)

            Text("\(request.peerName) wants to share")
                .font(.title3.bold())

            VStack(spacing: 4) {
                Text("CONFIRM MATCHING PIN ON SAMSUNG")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                Text(request.pinCode)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .tracking(6)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            List(request.attachments) { item in
                HStack {
                    Image(systemName: item.isText ? "text.quote" : "doc.fill")
                        .foregroundStyle(.secondary)
                    Text(item.name)
                        .lineLimit(1)
                    Spacer()
                    Text(FileDestinationResolver.formatByteCount(item.size))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Button("Decline") {
                    onDecision(false)
                }
                .keyboardShortcut(.cancelAction)

                Button("Accept (\(FileDestinationResolver.formatByteCount(request.totalBytes)))") {
                    onDecision(true)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}
