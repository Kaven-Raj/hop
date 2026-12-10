import AppKit
import SwiftUI

enum DefaultsKey {
    static let startServerOnLaunch = "startServerOnLaunch"
}

@main
struct HopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            HopMenu(server: appDelegate.server)
        } label: {
            MenuBarIcon(server: appDelegate.server)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let server = ServerController()
    private var signalSources: [DispatchSourceSignal] = []
    private var menuObserver: NSObjectProtocol?

    override init() {
        super.init()
        UserDefaults.standard.register(defaults: [DefaultsKey.startServerOnLaunch: true])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignals()

        // Hop has no other menus, so any menu opening is ours.
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.server.refresh() }
        }

        if UserDefaults.standard.bool(forKey: DefaultsKey.startServerOnLaunch) {
            server.start()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        server.stopAndWait()
        return .terminateNow
    }

    /// Routes SIGTERM/SIGINT/SIGHUP through normal termination so golink is
    /// stopped even when Hop is killed from the command line.
    private func handleTerminationSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }
}

struct MenuBarIcon: View {
    @ObservedObject var server: ServerController

    var body: some View {
        switch server.state {
        case .running:
            Image(systemName: "hare.fill")
        case .starting, .stopped:
            Image(systemName: "hare")
        case .error:
            Image(systemName: "exclamationmark.triangle")
        }
    }
}

struct HopMenu: View {
    @ObservedObject var server: ServerController
    @AppStorage(DefaultsKey.startServerOnLaunch) private var startServerOnLaunch = true

    var body: some View {
        Text(server.statusText)

        Button(server.canStop ? "Stop Server" : "Start Server") {
            server.canStop ? server.stop() : server.start()
        }

        Button("Open go/") {
            NSWorkspace.shared.open(ServerConfig.localURL)
        }
        .disabled(server.state != .running)

        Divider()

        Button("Open Data Folder") {
            try? Paths.ensureDirectories()
            NSWorkspace.shared.activateFileViewerSelecting([Paths.appSupport])
        }

        Button("View Log") {
            openLogInConsole()
        }

        Divider()

        Toggle("Start Server When Hop Opens", isOn: $startServerOnLaunch)

        Divider()

        Button("Quit Hop") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func openLogInConsole() {
        let log = Paths.serverLog
        try? Paths.ensureDirectories()
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open([log], withApplicationAt: console, configuration: NSWorkspace.OpenConfiguration())
    }
}
