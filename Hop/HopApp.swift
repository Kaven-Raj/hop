import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum DefaultsKey {
    static let startServerOnLaunch = "startServerOnLaunch"
    static let openedLinkAfterSetup = "openedLinkAfterSetup"
    static let launcherShortcut = "launcherShortcut"
    static let launcherTheme = "launcherTheme"
    static let shownWelcome = "shownWelcome"
    static let addedStarterLinks = "addedStarterLinks"
}

/// Links a new install starts with, so there's something to try.
enum StarterLinks {
    static let entries = [
        LinkFile.Entry(short: "google", long: "https://www.google.com"),
        LinkFile.Entry(short: "gmail", long: "https://mail.google.com"),
    ]
}

@main
struct HopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            HopMenu(server: appDelegate.server, setup: appDelegate.setup, loginItem: appDelegate.loginItem,
                    app: appDelegate)
        } label: {
            MenuBarIcon(server: appDelegate.server, setup: appDelegate.setup)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let server: ServerController
    let setup: SetupManager
    let loginItem: LoginItem
    private var signalSources: [DispatchSourceSignal] = []
    private var menuObserver: NSObjectProtocol?
    private var stateObserver: AnyCancellable?
    private(set) var launcher: LauncherController!
    private let windows = WindowPresenter()
    private var hotKey: HotKey?
    /// True on a fresh install until the starter links are saved.
    private var needsStarterLinks = false

    override init() {
        server = ServerController()
        setup = SetupManager(log: server.log)
        loginItem = LoginItem(log: server.log)
        super.init()
        UserDefaults.standard.register(defaults: [
            DefaultsKey.startServerOnLaunch: true,
            DefaultsKey.launcherShortcut: LauncherShortcut.defaultID,
        ])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignals()
        BrowserOpener.prepare()

        // Only a new install gets starter links; anyone with a database keeps it as is.
        if !UserDefaults.standard.bool(forKey: DefaultsKey.addedStarterLinks) {
            if FileManager.default.fileExists(atPath: Paths.database.path) {
                UserDefaults.standard.set(true, forKey: DefaultsKey.addedStarterLinks)
            } else {
                needsStarterLinks = true
            }
        }

        // Hop has no other menus, so any menu opening is ours.
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.server.refresh()
                self?.refreshSetup()
                self?.loginItem.refresh()
            }
        }

        // Once the server is up, check that hop/ reaches it.
        stateObserver = server.$state
            .removeDuplicates()
            .sink { [weak self] state in
                guard state == .running else { return }
                self?.refreshSetup(serverRunning: true)
                self?.addStarterLinksIfNeeded()
            }

        launcher = LauncherController(
            baseURL: { [unowned self] in setup.serverURL },
            isServerRunning: { [unowned self] in server.state == .running },
            note: { [unowned self] in server.log.note($0) }
        )
        hotKey = HotKey { [weak self] in self?.launcher.toggle() }
        applyLauncherShortcut(reportFailure: false)

        refreshSetup()
        if UserDefaults.standard.bool(forKey: DefaultsKey.startServerOnLaunch) {
            server.start()
        }

        if !UserDefaults.standard.bool(forKey: DefaultsKey.shownWelcome) {
            UserDefaults.standard.set(true, forKey: DefaultsKey.shownWelcome)
            showWelcome()
        }
    }

    func showWelcome() {
        windows.show(id: "welcome", title: "Welcome to Hop", size: WelcomeView.size, resizable: false) {
            WelcomeView(server: server, setup: setup, loginItem: loginItem, app: self,
                        close: { [unowned self] in windows.close(id: "welcome") })
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        server.stopAndWait()
        return .terminateNow
    }

    // MARK: - Launcher

    var launcherShortcut: LauncherShortcut? {
        let id = UserDefaults.standard.string(forKey: DefaultsKey.launcherShortcut) ?? LauncherShortcut.defaultID
        if id == LauncherShortcut.noneID { return nil }
        // A shortcut from an older version that's no longer offered.
        return LauncherShortcut.preset(id: id) ?? LauncherShortcut.preset(id: LauncherShortcut.defaultID)
    }

    /// Registers the chosen launcher shortcut, or none.
    func applyLauncherShortcut(reportFailure: Bool = true) {
        guard let shortcut = launcherShortcut else {
            hotKey?.unregister()
            return
        }
        if hotKey?.register(shortcut) != true {
            let reason: String
            if case .doubleTap = shortcut.trigger {
                reason = "macOS wouldn't let Hop watch the Command keys."
            } else {
                reason = "Another app may be using it."
            }
            server.log.note("Couldn't use \(shortcut.title) for the launcher. \(reason)")
            if reportFailure {
                showAlert(title: "\(shortcut.title) isn't available",
                          text: "\(reason) Choose a different launcher shortcut from the menu.")
            }
        }
    }

    // MARK: - Setup

    func refreshSetup(serverRunning: Bool? = nil) {
        let running = serverRunning ?? (server.state == .running)
        Task { await setup.refresh(serverRunning: running) }
    }

    func finishSetup() {
        let result = setup.install()
        guard case .succeeded = result else {
            handle(result, action: "Setup")
            return
        }
        if !server.canStop { server.start() }
        Task {
            // hop/ can only be checked while golink is up.
            guard await waitForServer() else {
                refreshSetup()
                return
            }
            await setup.refresh(serverRunning: true)
            if setup.forwarding == .fails {
                showAlert(
                    title: "\(ServerConfig.linkHost)/ isn't reaching Hop yet",
                    text: "Setup finished, but \(ServerConfig.linkURL) didn't reach the server. Details are in the log."
                )
            } else if !UserDefaults.standard.bool(forKey: DefaultsKey.openedLinkAfterSetup) {
                // Browsers treat a bare "hop/foo" as a search until they've
                // loaded http://hop/ once, so do that for the default browser.
                UserDefaults.standard.set(true, forKey: DefaultsKey.openedLinkAfterSetup)
                // Going through Safari's Automation route here means its
                // permission prompt comes up during setup, not on first use.
                let opened = BrowserOpener.open(ServerConfig.linkURL, launchSafari: true) { server.log.note($0) }
                server.log.note(opened ? "Opened \(ServerConfig.linkURL) in the default browser"
                                       : "Couldn't open \(ServerConfig.linkURL) in the default browser")
            }
        }
    }

    private func addStarterLinksIfNeeded() {
        guard needsStarterLinks else { return }
        needsStarterLinks = false
        Task {
            let client = GolinkClient()
            do {
                let existing = Set(try await client.links().map(\.short))
                for entry in StarterLinks.entries where !existing.contains(entry.short) {
                    try await client.save(entry)
                }
                UserDefaults.standard.set(true, forKey: DefaultsKey.addedStarterLinks)
                server.log.note("Added starter links")
            } catch {
                // Try again the next time the server comes up.
                needsStarterLinks = true
                server.log.note("Couldn't add starter links: \(error.localizedDescription)")
            }
        }
    }

    /// Waits for a starting server to come up. False if it stops or fails.
    private func waitForServer() async -> Bool {
        while server.state == .starting {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return server.state == .running
    }

    func removeSetup() {
        handle(setup.remove(), action: "Remove Setup")
    }

    private func handle(_ result: SetupManager.PrivilegedResult, action: String) {
        if case .failed(let message) = result {
            showAlert(title: "\(action) didn't finish", text: "\(message)\n\nDetails are in the log.")
        }
        refreshSetup()
    }

    // MARK: - Sharing links

    func showShareLinks() {
        windows.show(id: "share", title: "Share Links", size: NSSize(width: 580, height: 520)) {
            ShareLinksView(model: ShareLinksModel(), serverRunning: { [unowned self] in server.state == .running })
        }
    }

    func chooseLinksToImport() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.hopLinks, .json, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a .hop file someone shared with you, or a golink export."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importLinks(from: url)
    }

    func importLinks(from url: URL) {
        let id = "import:\(url.standardizedFileURL.path)"
        windows.show(id: id, title: "Import Links", size: NSSize(width: 600, height: 540)) {
            ImportLinksView(
                model: ImportLinksModel(
                    fileURL: url,
                    waitForServer: { [unowned self] in await waitForRunningServer() },
                    note: { [unowned self] in server.log.note($0) }
                ),
                close: { [unowned self] in windows.close(id: id) }
            )
        }
    }

    /// Opening a .hop file can launch Hop, so give the server a moment to start.
    private func waitForRunningServer() async -> Bool {
        for _ in 0..<80 where server.state != .running {
            if case .error = server.state { return false }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return server.state == .running
    }

    /// Double-clicking a .hop file, or dropping one on Hop.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(importLinks(from:))
    }

    // MARK: - Login item

    func setOpenAtLogin(_ enabled: Bool) {
        if let error = loginItem.set(enabled: enabled) {
            showAlert(title: "Couldn't change Open at Login", text: error)
        } else if enabled, loginItem.needsApproval {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Allow Hop in Login Items"
            alert.informativeText = "Hop is switched off in System Settings → General → Login Items. Turn it on there so Hop opens when you log in."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { loginItem.openSystemSettings() }
        }
    }

    private func showAlert(title: String, text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Signals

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

struct HopMenu: View {
    @ObservedObject var server: ServerController
    @ObservedObject var setup: SetupManager
    @ObservedObject var loginItem: LoginItem
    let app: AppDelegate
    @AppStorage(DefaultsKey.startServerOnLaunch) private var startServerOnLaunch = true
    @AppStorage(DefaultsKey.launcherShortcut) private var launcherShortcutID = LauncherShortcut.defaultID
    @AppStorage(DefaultsKey.launcherTheme) private var launcherTheme = LauncherTheme.defaultTheme

    var body: some View {
        Text(statusText)

        Button(server.canStop ? "Stop Server" : "Start Server") {
            server.canStop ? server.stop() : server.start()
        }

        Button("Open \(ServerConfig.linkHost)/") {
            BrowserOpener.open(setup.serverURL) { server.log.note($0) }
        }
        .disabled(server.state != .running)

        Button("Open Link…") {
            app.launcher.show()
        }
        .keyboardShortcut(LauncherShortcut.preset(id: launcherShortcutID)?.keyboardShortcut)

        Button("Share Links…") { app.showShareLinks() }
        Button("Import Links…") { app.chooseLinksToImport() }

        Divider()

        Button("Open Data Folder") {
            try? Paths.ensureDirectories()
            NSWorkspace.shared.activateFileViewerSelecting([Paths.appSupport])
        }

        Button("View Log") {
            openLogInConsole()
        }

        Divider()

        setupSection

        Divider()

        Toggle("Open Hop at Login", isOn: Binding(
            get: { loginItem.isEnabled },
            set: { app.setOpenAtLogin($0) }
        ))

        Toggle("Start Server When Hop Opens", isOn: $startServerOnLaunch)

        Picker("Open Link Shortcut", selection: Binding(
            get: { launcherShortcutID },
            set: { launcherShortcutID = $0; app.applyLauncherShortcut() }
        )) {
            ForEach(LauncherShortcut.presets) { Text($0.title).tag($0.id) }
            Text("None").tag(LauncherShortcut.noneID)
        }

        Picker("Launcher Theme", selection: $launcherTheme) {
            ForEach(LauncherTheme.allCases) { Text($0.title).tag($0) }
        }

        Divider()

        Button("Welcome to Hop…") { app.showWelcome() }

        Button("Quit Hop") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var statusText: String {
        guard server.state == .running else { return server.statusText }
        return setup.isVerified ? "Running on \(ServerConfig.linkHost)/" : "Running on \(ServerConfig.listenAddress)"
    }

    @ViewBuilder
    private var setupSection: some View {
        if case .existingOther(let address) = setup.hosts {
            Text("/etc/hosts maps \(ServerConfig.linkHost) to \(address)")
        }
        if setup.isComplete {
            Text("Setup complete ✓")
        } else if setup.needsRepair {
            Text("\(ServerConfig.linkHost)/ isn't reaching Hop")
            Button("Repair Setup…") { app.finishSetup() }
        } else {
            Button("Finish Setup…") { app.finishSetup() }
        }
        Menu("Advanced") {
            Button("Remove Setup…") { app.removeSetup() }
                .disabled(!setup.hasAnythingInstalled)
        }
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
