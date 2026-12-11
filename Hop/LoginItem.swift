import Foundation
import ServiceManagement

/// Whether Hop opens when you log in, so hop/ links work after a restart.
@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled = false
    /// Registered, but switched off in System Settings → Login Items.
    @Published private(set) var needsApproval = false

    private let log: LogWriter

    init(log: LogWriter) {
        self.log = log
        refresh()
    }

    /// The setting can change in System Settings, so re-read it when the menu opens.
    func refresh() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
    }

    /// Returns an error message, or nil on success.
    func set(enabled: Bool) -> String? {
        defer { refresh() }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                log.note("Hop will open at login")
            } else {
                try SMAppService.mainApp.unregister()
                log.note("Hop won't open at login")
            }
            return nil
        } catch {
            log.note("Couldn't change Open at Login: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
