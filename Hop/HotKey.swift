import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A shortcut the launcher can be opened with: a key chord, or a double tap
/// of a Command key.
struct LauncherShortcut: Identifiable {
    enum Trigger {
        case chord(keyCode: UInt32, carbonModifiers: UInt32, key: KeyEquivalent, modifiers: SwiftUI.EventModifiers)
        case doubleTap(CommandKey)
    }

    let id: String
    let title: String
    let trigger: Trigger

    static let defaultID = "double-tap-right-command"
    static let noneID = "none"

    static let presets: [LauncherShortcut] = [
        LauncherShortcut(id: "double-tap-right-command", title: "Double-tap Right ⌘", trigger: .doubleTap(.right)),
        LauncherShortcut(id: "double-tap-left-command", title: "Double-tap Left ⌘", trigger: .doubleTap(.left)),
        LauncherShortcut(id: "double-tap-either-command", title: "Double-tap Either ⌘", trigger: .doubleTap(.either)),
        chord("option-command-h", "⌥⌘H", optionKey | cmdKey, [.option, .command]),
        chord("control-command-h", "⌃⌘H", controlKey | cmdKey, [.control, .command]),
        chord("shift-command-h", "⇧⌘H", shiftKey | cmdKey, [.shift, .command]),
        chord("control-shift-h", "⌃⇧H", controlKey | shiftKey, [.control, .shift]),
        chord("control-option-command-h", "⌃⌥⌘H", controlKey | optionKey | cmdKey, [.control, .option, .command]),
    ]

    private static func chord(_ id: String, _ title: String, _ carbon: Int,
                              _ modifiers: SwiftUI.EventModifiers) -> LauncherShortcut {
        LauncherShortcut(id: id, title: title, trigger: .chord(keyCode: UInt32(kVK_ANSI_H), carbonModifiers: UInt32(carbon),
                                                               key: "h", modifiers: modifiers))
    }

    static func preset(id: String) -> LauncherShortcut? {
        presets.first { $0.id == id }
    }

    /// How to use it, as a sentence start: "Press ⌥⌘H" or "Double-tap Right ⌘".
    var instruction: String {
        if case .chord = trigger { return "Press \(title)" }
        return title
    }

    /// For showing next to a menu item; a double tap has no menu equivalent.
    var keyboardShortcut: KeyboardShortcut? {
        guard case let .chord(_, _, key, modifiers) = trigger else { return nil }
        return KeyboardShortcut(key, modifiers: modifiers)
    }
}

enum CommandKey {
    case left, right, either
}

/// A system-wide launcher shortcut. Chords are registered through Carbon
/// and double taps are watched as modifier changes; neither needs
/// Accessibility or Input Monitoring permission.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var doubleTap: DoubleTapMonitor?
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
        let keyCode: UInt32, carbonModifiers: UInt32
        switch shortcut.trigger {
        case let .doubleTap(key):
            let monitor = DoubleTapMonitor(key: key) { [weak self] in self?.action() }
            doubleTap = monitor
            return monitor.start()
        case let .chord(code, modifiers, _, _):
            keyCode = code
            carbonModifiers = modifiers
        }
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x484F_5021), id: 1) // "HOP!"
        let status = RegisterEventHotKey(keyCode, carbonModifiers, id,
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
        doubleTap?.stop()
        doubleTap = nil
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

/// Notices two quick taps of a Command key on its own, from modifier-change
/// events, which apps can watch without any permission.
///
/// It fires on the second press. The first tap must be short with no other
/// modifier held, and no other key or click may come between the first tap
/// starting and the second press, so ⌘C then ⌘V isn't one.
final class DoubleTapMonitor {
    /// Longest a tap may be held, and longest between the two taps.
    static let maxHold: TimeInterval = 0.3
    static let maxGap: TimeInterval = 0.35

    private let key: CommandKey
    private let action: () -> Void
    private var monitors: [Any] = []

    /// When the watched key went down, if it's down now as a clean tap.
    private var pressedAt: TimeInterval?
    /// When the first tap began and ended, waiting for a second.
    private var firstTap: (start: TimeInterval, end: TimeInterval)?

    // Device-dependent bits of the modifier flags: which Command key is down.
    private static let leftCommandBit: UInt = 0x08
    private static let rightCommandBit: UInt = 0x10

    init(key: CommandKey, action: @escaping () -> Void) {
        self.key = key
        self.action = action
    }

    deinit { stop() }

    /// Returns false if macOS wouldn't let Hop watch modifier changes.
    func start() -> Bool {
        stop()
        // The global monitor sees other apps' events; the local one sees Hop's
        // own, so a double tap also closes the launcher.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] in
            self?.handle($0)
        }) {
            monitors.append(global)
        } else {
            return false
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitors.append(local)
        }
        return true
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        pressedAt = nil
        firstTap = nil
    }

    private func handle(_ event: NSEvent) {
        let now = event.timestamp
        let flags = event.modifierFlags
        let raw = flags.rawValue
        let leftDown = raw & Self.leftCommandBit != 0
        let rightDown = raw & Self.rightCommandBit != 0
        // Caps Lock stays on, so it doesn't count as holding a modifier.
        let others = flags.intersection([.shift, .option, .control, .function])

        let isWatched: Bool
        switch (event.keyCode, key) {
        case (UInt16(kVK_Command), .left), (UInt16(kVK_RightCommand), .right),
             (UInt16(kVK_Command), .either), (UInt16(kVK_RightCommand), .either):
            isWatched = true
        default:
            isWatched = false
        }
        // Any other modifier change breaks the sequence.
        guard isWatched, others.isEmpty, !(leftDown && rightDown) else {
            pressedAt = nil
            firstTap = nil
            return
        }

        let down = event.keyCode == UInt16(kVK_RightCommand) ? rightDown : leftDown
        if down {
            // The second press fires right away, rather than waiting for its
            // release, which would add however long the key is held.
            if let first = firstTap {
                firstTap = nil
                pressedAt = nil
                // Soon enough, and no other key or click since the first tap began.
                if now - first.end <= Self.maxGap, !Self.inputSince(first.start) {
                    action()
                    return
                }
            }
            pressedAt = now
            return
        }

        // Released: a quick, clean first tap waits for a second press. The
        // second press's release lands here too, with pressedAt cleared.
        guard let start = pressedAt, now - start <= Self.maxHold else {
            pressedAt = nil
            firstTap = nil
            return
        }
        pressedAt = nil
        firstTap = (start, now)
    }

    /// True if a key or mouse button went down after `time`, in seconds since
    /// startup like event timestamps. Rules out ⌘C then ⌘V, or two ⌘-clicks.
    private static func inputSince(_ time: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - time
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        return types.contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < elapsed
        }
    }
}
