import AppKit

/// Opens a link in the default browser.
///
/// Safari and Chrome, handed a link by another app, put it in the window
/// used last, even on another desktop, and bringing that window forward
/// switches desktops. So when one of them is the default and running, Hop
/// puts the link in its window on the current desktop, or in a new window
/// here if it has none. Any other browser, or any failure (such as the user
/// declining Automation access), uses the normal route.
@MainActor
enum BrowserOpener {
    static let safariID = "com.apple.Safari"
    static let chromeID = "com.google.Chrome"

    /// With `launchSafari` false, a closed Safari is left to the normal route,
    /// which launches it without asking for Automation access. A closed Chrome
    /// always is, since Chrome opens its own windows as it launches. Returns
    /// whether the link was handed to a browser.
    @discardableResult
    static func open(_ url: URL, launchSafari: Bool = false, note: (String) -> Void) -> Bool {
        switch defaultBrowserID(for: url) {
        case safariID where launchSafari || isRunning(safariID):
            if let error = openInSafariHere(url) {
                note("Couldn't open \(url.absoluteString) in Safari (\(error)); opening it the usual way")
            } else {
                return true
            }
        case chromeID where isRunning(chromeID):
            if let error = openInChromeHere(url) {
                note("Couldn't open \(url.absoluteString) in Chrome (\(error)); opening it the usual way")
            } else {
                return true
            }
        default:
            break
        }
        return NSWorkspace.shared.open(url)
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func defaultBrowserID(for url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    /// The app's windows on the current desktop (one per display), front to
    /// back, by window number. The browser's own "front window" can't be used:
    /// on a desktop where it has no windows, Safari lists them in a fixed
    /// order, often starting with a minimized one.
    private static func windowsHere(of bundleID: String) -> [Int] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
              let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return info.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return window[kCGWindowNumber as String] as? Int
        }
    }

    private static func quoted(_ url: URL) -> String {
        "\"" + url.absoluteString
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Runs a script; returns nil on success, or a short description of what went wrong.
    private static func run(_ script: NSAppleScript?) -> String? {
        guard let script else { return "script didn't compile" }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return nil }
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        let message = error[NSAppleScript.errorMessage] as? String ?? "unknown error"
        return "\(message), \(number)"
    }

    /// Returns nil on success, or a short description of what went wrong.
    private static func openInSafariHere(_ url: URL) -> String? {
        // Safari's AppleScript window ids are these window numbers.
        let here = "{" + windowsHere(of: safariID).map(String.init).joined(separator: ", ") + "}"
        // The on-screen list can include windows that aren't browser windows,
        // such as Settings, so take the first one Safari has tabs for.
        let source = """
        tell application id "\(safariID)"
            set targetWindow to missing value
            repeat with windowID in \(here)
                try
                    set candidate to window id (contents of windowID)
                    count of tabs of candidate
                    set targetWindow to candidate
                    exit repeat
                end try
            end repeat
            if targetWindow is missing value then
                make new document with properties {URL:\(quoted(url))}
            else
                tell targetWindow
                    set newTab to make new tab at end of tabs with properties {URL:\(quoted(url))}
                    set current tab to newTab
                    set index to 1
                end tell
            end if
            activate
        end tell
        """
        return run(NSAppleScript(source: source))
    }

    /// Compiled once: it's the same every time, and compiling takes a while.
    private static let activateChrome: NSAppleScript? = {
        let script = NSAppleScript(source: "tell application id \"\(chromeID)\" to activate")
        script?.compileAndReturnError(nil)
        return script
    }()

    /// Returns nil on success, or a short description of what went wrong.
    private static func openInChromeHere(_ url: URL) -> String? {
        // Chrome's AppleScript window ids aren't window numbers, so its window
        // here can't be named. Instead: with none here, make one; otherwise
        // bring Chrome forward, which stays on this desktop and makes the
        // window here the one Chrome uses, then hand it the link as usual.
        if windowsHere(of: chromeID).isEmpty {
            return run(NSAppleScript(source: """
            tell application id "\(chromeID)"
                set newWindow to make new window
                set URL of active tab of newWindow to \(quoted(url))
                activate
            end tell
            """))
        }
        if let error = run(activateChrome) { return error }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) else {
            return "Chrome not found"
        }
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        return nil
    }
}
