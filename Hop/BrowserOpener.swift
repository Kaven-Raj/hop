import AppKit

/// Opens a link in the default browser.
///
/// Safari picks its own window for links handed to it by other apps, and it
/// skips windows showing a Tab Group, so links can land on another desktop.
/// When Safari is the default, ask it directly to open the link in a new tab
/// of its front window. Any other browser, or any failure (such as the user
/// declining Automation access), uses the normal route.
@MainActor
enum BrowserOpener {
    static let safariID = "com.apple.Safari"

    /// With `launchSafari` false, a closed Safari is left to the normal route,
    /// which launches it without asking for Automation access. Returns whether
    /// the link was handed to a browser.
    @discardableResult
    static func open(_ url: URL, launchSafari: Bool = false, note: (String) -> Void) -> Bool {
        if defaultBrowserID(for: url) == safariID,
           launchSafari || !NSRunningApplication.runningApplications(withBundleIdentifier: safariID).isEmpty {
            if let error = openInSafariFrontWindow(url) {
                note("Couldn't open \(url.absoluteString) in Safari's front window (\(error)); opening it the usual way")
            } else {
                return true
            }
        }
        return NSWorkspace.shared.open(url)
    }

    static func defaultBrowserID(for url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    /// Returns nil on success, or a short description of what went wrong.
    private static func openInSafariFrontWindow(_ url: URL) -> String? {
        let link = url.absoluteString
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application id "\(safariID)"
            if (count of windows) is 0 then
                make new document with properties {URL:"\(link)"}
            else
                tell front window
                    set newTab to make new tab at end of tabs with properties {URL:"\(link)"}
                    set current tab to newTab
                end tell
            end if
            activate
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return "script didn't compile" }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return nil }
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        let message = error[NSAppleScript.errorMessage] as? String ?? "unknown error"
        return "\(message), \(number)"
    }
}
