import SwiftUI
import AppKit
import NearbyShareCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: TransferCoordinator?
    private var pendingOpenedURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !pendingOpenedURLs.isEmpty, let coordinator {
            coordinator.stageURLs(pendingOpenedURLs)
            pendingOpenedURLs.removeAll()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let coordinator {
            coordinator.stageURLs(urls)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            pendingOpenedURLs.append(contentsOf: urls)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }
}

@main
struct NearbyShareMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator: TransferCoordinator

    init() {
        let coord = TransferCoordinator()
        _coordinator = StateObject(wrappedValue: coord)
        coord.startServices()
    }

    var body: some Scene {
        WindowGroup("Nearby Share for Mac", id: "main") {
            MainView(coordinator: coordinator)
                .onAppear {
                    appDelegate.coordinator = coordinator
                }
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 840, height: 640)

        MenuBarExtra("Nearby Share", systemImage: "wave.3.right.circle.fill") {
            MenuBarView(coordinator: coordinator)
        }
        .menuBarExtraStyle(.window)
    }
}
