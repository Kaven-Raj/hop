import AppKit
import SwiftUI

/// The hare in the menu bar, drawn to show the server's state at a glance.
struct MenuBarIcon: View {
    @ObservedObject var server: ServerController
    @ObservedObject var setup: SetupManager

    var body: some View {
        Image(nsImage: HareIcon.image(for: look))
            .help(tooltip)
    }

    private var look: HareIcon.Look {
        switch server.state {
        case .running: setup.needsRepair ? .warning : .running
        case .starting: .starting
        case .stopped: .stopped
        case .error: .error
        }
    }

    private var tooltip: String {
        switch look {
        case .running: "Hop is running"
        case .warning: "Hop is running, but \(ServerConfig.linkHost)/ isn't reaching it"
        case .starting: "Hop is starting"
        case .stopped: "Hop's server is stopped"
        case .error: "Hop's server has a problem"
        }
    }
}

/// Template images for the menu bar: a solid hare when all is well, an
/// outline while it isn't serving, and a badge or slash for problems.
enum HareIcon {
    enum Look: CaseIterable {
        case running, warning, starting, stopped, error
    }

    private static var cache: [Look: NSImage] = [:]
    private static let size = NSSize(width: 22, height: 18)

    static func image(for look: Look) -> NSImage {
        if let image = cache[look] { return image }
        let image = draw(look)
        cache[look] = image
        return image
    }

    private static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    private static func draw(_ look: Look) -> NSImage {
        let filled = look == .running || look == .warning
        let hare = symbol(filled ? "hare.fill" : "hare", pointSize: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let hare, let context = NSGraphicsContext.current?.cgContext else { return false }
            let hareRect = NSRect(x: (rect.width - hare.size.width) / 2, y: (rect.height - hare.size.height) / 2,
                                  width: hare.size.width, height: hare.size.height)
            // The starting hare is faint until golink answers.
            hare.draw(in: hareRect, from: .zero, operation: .sourceOver, fraction: look == .starting ? 0.45 : 1)

            switch look {
            case .running, .starting:
                break
            case .stopped:
                // A slash, with a gap cut around it so it reads against the hare.
                let from = NSPoint(x: rect.minX + 3, y: rect.maxY - 1)
                let to = NSPoint(x: rect.maxX - 3, y: rect.minY + 1)
                let path = NSBezierPath()
                path.move(to: from)
                path.line(to: to)
                path.lineCapStyle = .round
                context.setBlendMode(.clear)
                path.lineWidth = 4.5
                path.stroke()
                context.setBlendMode(.normal)
                NSColor.black.setStroke()
                path.lineWidth = 1.6
                path.stroke()
            case .warning, .error:
                // An exclamation badge in the bottom-right corner.
                let badge = NSRect(x: rect.maxX - 10, y: rect.minY, width: 10, height: 10)
                context.setBlendMode(.clear)
                NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
                context.setBlendMode(.normal)
                NSColor.black.setFill()
                NSBezierPath(ovalIn: badge).fill()
                context.setBlendMode(.clear)
                let bar = NSRect(x: badge.midX - 0.8, y: badge.minY + 4, width: 1.6, height: 4)
                NSBezierPath(roundedRect: bar, xRadius: 0.8, yRadius: 0.8).fill()
                NSBezierPath(ovalIn: NSRect(x: badge.midX - 0.85, y: badge.minY + 1.6, width: 1.7, height: 1.7)).fill()
                context.setBlendMode(.normal)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Hop"
        return image
    }
}
