import AppKit
import SwiftUI

/// How the launcher box looks. Chosen from the menu bar.
enum LauncherTheme: String, CaseIterable, Identifiable {
    case system, light, dark, cyberpunk

    static let defaultTheme = LauncherTheme.system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        case .cyberpunk: "Cyberpunk"
        }
    }

    static func stored() -> LauncherTheme {
        UserDefaults.standard.string(forKey: DefaultsKey.launcherTheme).flatMap(LauncherTheme.init) ?? defaultTheme
    }

    /// nil follows the system's light or dark mode.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark, .cyberpunk: NSAppearance(named: .darkAqua)
        }
    }

    var isNeon: Bool { self == .cyberpunk }

    // MARK: - Cyberpunk palette

    enum Neon {
        static let pink = Color(red: 1.0, green: 0.16, blue: 0.43)
        static let cyan = Color(red: 0.02, green: 0.85, blue: 0.91)
        static let yellow = Color(red: 0.99, green: 0.93, blue: 0.05)
        static let ice = Color(red: 0.82, green: 0.97, blue: 1.0)
        static let dim = Color(red: 0.55, green: 0.47, blue: 0.75)
        static let night = Color(red: 0.035, green: 0.02, blue: 0.08)

        static let nsCyan = NSColor(red: 0.02, green: 0.85, blue: 0.91, alpha: 1)
        static let nsPink = NSColor(red: 1.0, green: 0.16, blue: 0.43, alpha: 1)
        static let nsDim = NSColor(red: 0.55, green: 0.47, blue: 0.75, alpha: 0.8)
    }

    // MARK: - Fonts

    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: isNeon ? .monospaced : .default)
    }

    func nsFont(size: CGFloat) -> NSFont {
        isNeon ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }
}

/// The cyberpunk backdrop: near-black glass, faint scanlines and a pink-to-cyan edge.
struct NeonBackdrop: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        ZStack {
            shape.fill(LauncherTheme.Neon.night.opacity(0.94))
            Canvas { context, size in
                var y: CGFloat = 0
                while y < size.height {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                 with: .color(.white.opacity(0.03)))
                    y += 3
                }
            }
            .clipShape(shape)
            shape.strokeBorder(
                LinearGradient(colors: [LauncherTheme.Neon.pink, LauncherTheme.Neon.cyan],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.5
            )
            shape.strokeBorder(LauncherTheme.Neon.pink.opacity(0.35), lineWidth: 4)
                .blur(radius: 4)
                .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}
