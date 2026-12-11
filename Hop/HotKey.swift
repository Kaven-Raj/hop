import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A shortcut the launcher can be opened with.
struct LauncherShortcut: Identifiable {
    let id: String
    let title: String
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let key: KeyEquivalent
    let modifiers: SwiftUI.EventModifiers

    static let defaultID = "option-command-h"
    static let noneID = "none"

    static let presets: [LauncherShortcut] = [
        make("option-command-h", "⌥⌘H", optionKey | cmdKey, [.option, .command]),
        make("control-command-h", "⌃⌘H", controlKey | cmdKey, [.control, .command]),
        make("shift-command-h", "⇧⌘H", shiftKey | cmdKey, [.shift, .command]),
        make("control-shift-h", "⌃⇧H", controlKey | shiftKey, [.control, .shift]),
        make("control-option-command-h", "⌃⌥⌘H", controlKey | optionKey | cmdKey, [.control, .option, .command]),
    ]

    private static func make(_ id: String, _ title: String, _ carbon: Int,
                             _ modifiers: SwiftUI.EventModifiers) -> LauncherShortcut {
        LauncherShortcut(id: id, title: title, keyCode: UInt32(kVK_ANSI_H), carbonModifiers: UInt32(carbon),
                         key: "h", modifiers: modifiers)
    }

    static func preset(id: String) -> LauncherShortcut? {
        presets.first { $0.id == id }
    }

    var keyboardShortcut: KeyboardShortcut { KeyboardShortcut(key, modifiers: modifiers) }
}

/// A system-wide keyboard shortcut, registered through Carbon so it needs no
/// Accessibility permission.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    deinit {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// Replaces any current shortcut. Returns false if macOS refused it.
    func register(_ shortcut: LauncherShortcut) -> Bool {
        unregister()
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x484F_5021), id: 1) // "HOP!"
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id,
                                         GetEventDispatcherTarget(), 0, &hotKeyRef)
        if status != noErr {
            hotKeyRef = nil
            return false
        }
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &eventType, context, &handlerRef)
    }
}
