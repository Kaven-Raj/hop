import AppKit
import SwiftUI

/// How the launcher box looks. Chosen from the menu bar.
enum LauncherTheme: String, CaseIterable, Identifiable {
    case system, light, dark, cyberpunk, retro, terminal, paper, highContrast

    static let defaultTheme = LauncherTheme.system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        case .cyberpunk: "Cyberpunk"
        case .retro: "Retro"
        case .terminal: "Terminal"
        case .paper: "Paper"
        case .highContrast: "High Contrast"
        }
    }

    static func stored() -> LauncherTheme {
        UserDefaults.standard.string(forKey: DefaultsKey.launcherTheme).flatMap(LauncherTheme.init) ?? defaultTheme
    }

    /// nil follows the system's light or dark mode.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light, .retro, .paper: NSAppearance(named: .aqua)
        case .dark, .cyberpunk, .terminal, .highContrast: NSAppearance(named: .darkAqua)
        }
    }

    /// The plain themes sit on the system's frosted material; the rest draw their own.
    var isPlain: Bool { [.system, .light, .dark].contains(self) }

    var cornerRadius: CGFloat {
        switch self {
        case .retro: 0
        case .paper, .terminal: 6
        default: 12
        }
    }

    /// Room above the text field for Retro's title bar.
    var headerHeight: CGFloat { self == .retro ? 24 : 0 }

    var fieldFontSize: CGFloat { self == .retro ? 18 : 22 }

    // MARK: - Fonts

    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .cyberpunk, .terminal:
            .system(size: size, weight: weight, design: .monospaced)
        case .retro:
            .custom(weight == .regular ? "Tahoma" : "Tahoma-Bold", size: size)
        case .paper:
            .custom(weight == .regular ? "AmericanTypewriter" : "AmericanTypewriter-Semibold", size: size)
        case .highContrast:
            .system(size: size, weight: weight == .regular ? .semibold : .bold)
        default:
            .system(size: size, weight: weight)
        }
    }

    func nsFont(size: CGFloat) -> NSFont {
        switch self {
        case .cyberpunk, .terminal: .monospacedSystemFont(ofSize: size, weight: .regular)
        case .retro: NSFont(name: "Tahoma", size: size) ?? .systemFont(ofSize: size)
        case .paper: NSFont(name: "AmericanTypewriter", size: size) ?? .systemFont(ofSize: size)
        case .highContrast: .systemFont(ofSize: size, weight: .semibold)
        default: .systemFont(ofSize: size)
        }
    }

    // MARK: - Colors

    /// The "hop/" before the text field.
    var prefixStyle: AnyShapeStyle {
        switch self {
        case .cyberpunk: AnyShapeStyle(Neon.pink)
        case .terminal: AnyShapeStyle(Phosphor.dim)
        case .retro: AnyShapeStyle(Retro.shadow)
        case .paper: AnyShapeStyle(Paper.faded)
        case .highContrast: AnyShapeStyle(Color.white)
        default: AnyShapeStyle(.secondary)
        }
    }

    var messageStyle: AnyShapeStyle {
        switch self {
        case .cyberpunk: AnyShapeStyle(Neon.yellow)
        case .terminal: AnyShapeStyle(Phosphor.green)
        case .retro: AnyShapeStyle(Color.black)
        case .paper: AnyShapeStyle(Paper.red)
        case .highContrast: AnyShapeStyle(HighContrast.yellow)
        default: AnyShapeStyle(.secondary)
        }
    }

    func shortStyle(selected: Bool) -> AnyShapeStyle {
        switch self {
        case .cyberpunk: AnyShapeStyle(selected ? Neon.cyan : Neon.ice)
        case .terminal: AnyShapeStyle(selected ? Phosphor.night : Phosphor.green)
        case .retro: AnyShapeStyle(selected ? Color.white : Color.black)
        case .paper: AnyShapeStyle(Paper.ink)
        case .highContrast: AnyShapeStyle(selected ? Color.black : Color.white)
        default: AnyShapeStyle(.primary)
        }
    }

    func longStyle(selected: Bool) -> AnyShapeStyle {
        switch self {
        case .cyberpunk: AnyShapeStyle(selected ? Neon.ice : Neon.dim)
        case .terminal: AnyShapeStyle(selected ? Phosphor.night : Phosphor.dim)
        case .retro: AnyShapeStyle(selected ? Color.white : Retro.shadow)
        case .paper: AnyShapeStyle(selected ? Paper.ink : Paper.faded)
        case .highContrast: AnyShapeStyle(selected ? Color.black : HighContrast.gray)
        default: AnyShapeStyle(selected ? .primary : .secondary)
        }
    }

    /// A soft glow behind text, for the themes that imitate light.
    var glow: Color? {
        switch self {
        case .cyberpunk: Neon.pink.opacity(0.8)
        case .terminal: Phosphor.green.opacity(0.7)
        default: nil
        }
    }

    var textColor: NSColor {
        switch self {
        case .cyberpunk: Neon.nsCyan
        case .terminal: NSColor(Phosphor.green)
        case .retro: .black
        case .paper: NSColor(Paper.ink)
        case .highContrast: .white
        default: .labelColor
        }
    }

    var placeholderColor: NSColor {
        switch self {
        case .cyberpunk: Neon.nsDim
        case .terminal: NSColor(Phosphor.dim).withAlphaComponent(0.7)
        case .retro: NSColor(Retro.shadow)
        case .paper: NSColor(Paper.faded).withAlphaComponent(0.7)
        case .highContrast: NSColor(HighContrast.gray)
        default: .placeholderTextColor
        }
    }

    var caretColor: NSColor {
        switch self {
        case .cyberpunk: Neon.nsPink
        case .terminal: NSColor(Phosphor.green)
        case .retro: .black
        case .paper: NSColor(Paper.ink)
        case .highContrast: NSColor(HighContrast.yellow)
        default: .textColor
        }
    }

    // MARK: - Palettes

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

    enum Phosphor {
        static let green = Color(red: 0.22, green: 1.0, blue: 0.42)
        static let dim = Color(red: 0.13, green: 0.6, blue: 0.26)
        static let night = Color(red: 0.02, green: 0.05, blue: 0.03)
    }

    enum Retro {
        static let face = Color(red: 0.75, green: 0.75, blue: 0.75)
        static let light = Color(red: 0.875, green: 0.875, blue: 0.875)
        static let shadow = Color(red: 0.5, green: 0.5, blue: 0.5)
        static let navy = Color(red: 0, green: 0, blue: 0.5)
        static let sky = Color(red: 0.06, green: 0.52, blue: 0.82)
    }

    enum Paper {
        static let sheet = Color(red: 0.97, green: 0.945, blue: 0.89)
        static let ink = Color(red: 0.18, green: 0.165, blue: 0.14)
        static let faded = Color(red: 0.48, green: 0.44, blue: 0.38)
        static let rule = Color(red: 0.55, green: 0.68, blue: 0.85)
        static let red = Color(red: 0.8, green: 0.25, blue: 0.25)
        static let marker = Color(red: 1.0, green: 0.89, blue: 0.3)
    }

    enum HighContrast {
        static let yellow = Color(red: 1.0, green: 0.84, blue: 0.0)
        static let gray = Color(white: 0.85)
    }
}

// MARK: - Backgrounds

/// Everything drawn behind the launcher's content, for themes that don't use the system material.
struct ThemeBackdrop: View {
    let theme: LauncherTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cornerRadius)
        Group {
            switch theme {
            case .cyberpunk:
                ZStack {
                    shape.fill(LauncherTheme.Neon.night.opacity(0.94))
                    Scanlines(opacity: 0.03).clipShape(shape)
                    shape.strokeBorder(
                        LinearGradient(colors: [LauncherTheme.Neon.pink, LauncherTheme.Neon.cyan],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.5
                    )
                    shape.strokeBorder(LauncherTheme.Neon.pink.opacity(0.35), lineWidth: 4)
                        .blur(radius: 4)
                        .clipShape(shape)
                }
            case .terminal:
                ZStack {
                    shape.fill(LauncherTheme.Phosphor.night.opacity(0.96))
                    RadialGradient(colors: [LauncherTheme.Phosphor.green.opacity(0.07), .clear],
                                   center: .center, startRadius: 0, endRadius: 320)
                        .clipShape(shape)
                    Scanlines(opacity: 0.045).clipShape(shape)
                    shape.strokeBorder(LauncherTheme.Phosphor.dim.opacity(0.7), lineWidth: 1)
                }
            case .retro:
                ZStack {
                    LauncherTheme.Retro.face
                    Bevel(raised: true)
                }
            case .paper:
                ZStack(alignment: .leading) {
                    shape.fill(LauncherTheme.Paper.sheet)
                    Rectangle().fill(LauncherTheme.Paper.red.opacity(0.5)).frame(width: 1).frame(maxHeight: .infinity).padding(.leading, 9)
                    shape.strokeBorder(LauncherTheme.Paper.faded.opacity(0.35), lineWidth: 0.5)
                }
            case .highContrast:
                ZStack {
                    shape.fill(Color.black)
                    shape.strokeBorder(Color.white, lineWidth: 2)
                }
            default:
                Color.clear
            }
        }
        .allowsHitTesting(false)
    }
}

/// The line between the text field and the list.
struct ThemeDivider: View {
    let theme: LauncherTheme

    var body: some View {
        switch theme {
        case .cyberpunk:
            Rectangle().fill(LauncherTheme.Neon.pink.opacity(0.4)).frame(height: 1)
        case .terminal:
            Rectangle().fill(LauncherTheme.Phosphor.dim.opacity(0.6)).frame(height: 1)
        case .retro:
            // An etched line: dark over light.
            VStack(spacing: 0) {
                Rectangle().fill(LauncherTheme.Retro.shadow).frame(height: 1)
                Rectangle().fill(Color.white).frame(height: 1)
            }
            .padding(.horizontal, 4)
            .frame(height: 1, alignment: .top)
        case .paper:
            Rectangle().fill(LauncherTheme.Paper.rule.opacity(0.6)).frame(height: 1)
        case .highContrast:
            Rectangle().fill(Color.white).frame(height: 1)
        default:
            Divider()
        }
    }
}

/// The background of the highlighted row.
struct ThemeHighlight: View {
    let theme: LauncherTheme

    var body: some View {
        switch theme {
        case .cyberpunk:
            ZStack(alignment: .leading) {
                LinearGradient(colors: [LauncherTheme.Neon.pink.opacity(0.28), LauncherTheme.Neon.pink.opacity(0.04)],
                               startPoint: .leading, endPoint: .trailing)
                Rectangle().fill(LauncherTheme.Neon.cyan).frame(width: 3)
                    .shadow(color: LauncherTheme.Neon.cyan, radius: 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
        case .terminal:
            Rectangle().fill(LauncherTheme.Phosphor.green)
                .shadow(color: LauncherTheme.Phosphor.green.opacity(0.6), radius: 5)
        case .retro:
            Rectangle().fill(LauncherTheme.Retro.navy)
        case .paper:
            // A highlighter stroke, a little uneven.
            RoundedRectangle(cornerRadius: 2)
                .fill(LauncherTheme.Paper.marker.opacity(0.55))
                .padding(.vertical, 6)
                .rotationEffect(.degrees(-0.4))
        case .highContrast:
            RoundedRectangle(cornerRadius: 4).fill(LauncherTheme.HighContrast.yellow)
        default:
            RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.3))
        }
    }
}

/// Retro's title bar, with a close box.
struct RetroTitleBar: View {
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text("Open Link")
                .font(.custom("Tahoma-Bold", size: 11))
                .foregroundStyle(.white)
            Spacer()
            Text("×")
                .font(.custom("Tahoma-Bold", size: 12))
                .foregroundStyle(.black)
                .frame(width: 16, height: 14)
                .background(LauncherTheme.Retro.face)
                .overlay(Bevel(raised: true))
                .onTapGesture(perform: close)
        }
        .padding(.horizontal, 4)
        .frame(height: 18)
        .background(LinearGradient(colors: [LauncherTheme.Retro.navy, LauncherTheme.Retro.sky],
                                   startPoint: .leading, endPoint: .trailing))
        .padding(.horizontal, 3)
        .padding(.top, 3)
        .frame(height: LauncherTheme.retro.headerHeight, alignment: .top)
    }
}

/// Retro's sunken white box behind the text field and the list.
struct RetroWell: View {
    var body: some View {
        ZStack {
            Color.white
            Bevel(raised: false)
        }
        .allowsHitTesting(false)
    }
}

/// A two-pixel 3D edge: raised for windows and buttons, sunken for wells.
struct Bevel: View {
    let raised: Bool

    var body: some View {
        Canvas { context, size in
            let outerLight = raised ? LauncherTheme.Retro.light : LauncherTheme.Retro.shadow
            let outerDark = raised ? Color.black : Color.white
            let innerLight = raised ? Color.white : Color.black
            let innerDark = raised ? LauncherTheme.Retro.shadow : LauncherTheme.Retro.light
            edge(context, size, inset: 0, light: outerLight, dark: outerDark)
            edge(context, size, inset: 1, light: innerLight, dark: innerDark)
        }
        .allowsHitTesting(false)
    }

    private func edge(_ context: GraphicsContext, _ size: CGSize, inset i: CGFloat, light: Color, dark: Color) {
        let w = size.width, h = size.height
        context.fill(Path(CGRect(x: i, y: i, width: w - 2 * i, height: 1)), with: .color(light))
        context.fill(Path(CGRect(x: i, y: i, width: 1, height: h - 2 * i)), with: .color(light))
        context.fill(Path(CGRect(x: i, y: h - i - 1, width: w - 2 * i, height: 1)), with: .color(dark))
        context.fill(Path(CGRect(x: w - i - 1, y: i, width: 1, height: h - 2 * i)), with: .color(dark))
    }
}

/// Faint horizontal lines, like an old screen.
struct Scanlines: View {
    let opacity: Double

    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 0
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                             with: .color(.white.opacity(opacity)))
                y += 3
            }
        }
        .allowsHitTesting(false)
    }
}
