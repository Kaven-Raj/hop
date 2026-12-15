import AppKit
import Carbon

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

    // MARK: - Scripts

    /// Each script is a handler compiled once and then called with the link,
    /// since compiling takes about 50 ms. They're only compiled for the
    /// default browser, which is installed: compiling a script for an app
    /// that isn't installed can fail.

    /// Puts the link in a new tab of the first of `windowIDs` that's a browser
    /// window, or in a new window if none is. Safari's AppleScript window ids
    /// are window numbers. The on-screen list can include windows that aren't
    /// browser windows, such as Settings, so take the first one with tabs.
    private static let safariScript = compile("""
    on openLink(theURL, windowIDs)
        tell application id "\(safariID)"
            set targetWindow to missing value
            repeat with windowID in windowIDs
                try
                    set candidate to window id (contents of windowID)
                    count of tabs of candidate
                    set targetWindow to candidate
                    exit repeat
                end try
            end repeat
            if targetWindow is missing value then
                make new document with properties {URL:theURL}
            else
                tell targetWindow
                    set newTab to make new tab at end of tabs with properties {URL:theURL}
                    set current tab to newTab
                    set index to 1
                end tell
            end if
            activate
        end tell
    end openLink
    """)

    private static let chromeNewWindowScript = compile("""
    on openLink(theURL)
        tell application id "\(chromeID)"
            set newWindow to make new window
            set URL of active tab of newWindow to theURL
            activate
        end tell
    end openLink
    """)

    private static let chromeActivateScript = compile("""
    on activateChrome()
        tell application id "\(chromeID)" to activate
    end activateChrome
    """)

    /// Compiles the default browser's scripts ahead of the first link, so
    /// opening one doesn't wait for them.
    static func prepare() {
        switch defaultBrowserID(for: ServerConfig.linkURL) {
        case safariID: _ = safariScript
        case chromeID: _ = (chromeNewWindowScript, chromeActivateScript)
        default: break
        }
    }

    private static func compile(_ source: String) -> NSAppleScript? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        return script.compileAndReturnError(&error) ? script : nil
    }

    /// Calls a handler in a compiled script; returns nil on success, or a
    /// short description of what went wrong.
    private static func call(_ script: NSAppleScript?, _ handler: String, _ arguments: [NSAppleEventDescriptor]) -> String? {
        guard let script else { return "script didn't compile" }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        // AppleScript stores handler names in lowercase.
        event.setParam(NSAppleEventDescriptor(string: handler.lowercased()), forKeyword: AEKeyword(keyASSubroutineName))
        let list = NSAppleEventDescriptor.list()
        for (index, argument) in arguments.enumerated() {
            list.insert(argument, at: index + 1)
        }
        event.setParam(list, forKeyword: keyDirectObject)
        var error: NSDictionary?
        script.executeAppleEvent(event, error: &error)
        guard let error else { return nil }
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        let message = error[NSAppleScript.errorMessage] as? String ?? "unknown error"
        return "\(message), \(number)"
    }

    // MARK: - Opening

    /// Returns nil on success, or a short description of what went wrong.
    private static func openInSafariHere(_ url: URL) -> String? {
        let ids = NSAppleEventDescriptor.list()
        for (index, number) in windowsHere(of: safariID).enumerated() {
            ids.insert(NSAppleEventDescriptor(int32: Int32(truncatingIfNeeded: number)), at: index + 1)
        }
        return call(safariScript, "openLink", [NSAppleEventDescriptor(string: url.absoluteString), ids])
    }

    /// Returns nil on success, or a short description of what went wrong.
    private static func openInChromeHere(_ url: URL) -> String? {
        // Chrome's AppleScript window ids aren't window numbers, so its window
        // here can't be named. Instead: with none here, make one; otherwise
        // bring Chrome forward, which stays on this desktop and makes the
        // window here the one Chrome uses, then hand it the link as usual.
        if windowsHere(of: chromeID).isEmpty {
            return call(chromeNewWindowScript, "openLink", [NSAppleEventDescriptor(string: url.absoluteString)])
        }
        if let error = call(chromeActivateScript, "activateChrome", []) { return error }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) else {
            return "Chrome not found"
        }
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        return nil
    }
}
