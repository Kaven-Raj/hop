import AppKit
import Combine
import SwiftUI

/// The box the launcher shortcut opens: type a link name, press Return, and
/// it opens in the default browser.
@MainActor
final class LauncherController: NSObject, NSWindowDelegate {
    private let model = LauncherModel()
    private let panel: LauncherPanel
    private let effect = NSVisualEffectView()
    private let baseURL: () -> URL
    private let isServerRunning: () -> Bool
    private let note: (String) -> Void
    private var cancellables: Set<AnyCancellable> = []

    // What the links were last fetched from, to skip fetching when nothing changed.
    private var lastStamp: DatabaseStamp?
    private var lastFetch: Date?
    private var lastExport: Data?
    private var fetchGeneration = 0
    /// Fetch at least this often anyway, in case golink ever stops keeping its links in that file.
    private static let maxCacheAge: TimeInterval = 5 * 60

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 2
        return URLSession(configuration: config)
    }()

    static let width: CGFloat = 560

    init(baseURL: @escaping () -> URL, isServerRunning: @escaping () -> Bool,
         note: @escaping (String) -> Void) {
        self.baseURL = baseURL
        self.isServerRunning = isServerRunning
        self.note = note
        panel = LauncherPanel()
        super.init()

        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.masksToBounds = true
        setCornerRadius(LauncherTheme.defaultTheme.cornerRadius)

        let hosting = NSHostingView(rootView: LauncherView(model: model, onOpen: { [weak self] in self?.open($0) },
                                                           onCancel: { [weak self] in self?.hide() }))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        // The panel's size is set by resize(); don't let the old content's
        // height stop it from shrinking.
        hosting.sizingOptions = []
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        panel.delegate = self

        model.$rowCount.combineLatest(model.$message)
            .sink { [weak self] rows, message in self?.resize(rows: rows, message: message) }
            .store(in: &cancellables)
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let theme = LauncherTheme.stored()
        model.theme = theme
        panel.appearance = theme.appearance
        setCornerRadius(theme.cornerRadius)
        model.query = ""
        model.message = isServerRunning() ? nil : "Hop's server isn't running. Start it from the menu bar."
        position()
        panel.invalidateShadow()
        panel.makeKeyAndOrderFront(nil)
        if let field = model.field { panel.makeFirstResponder(field) }
        loadLinks()
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// Rounds the box. The layer's corner radius clips what Hop draws, but
    /// not the blur, which macOS draws behind the window over the whole
    /// rectangle; only the effect view's mask image shapes that.
    private func setCornerRadius(_ radius: CGFloat) {
        effect.layer?.cornerRadius = radius
        effect.maskImage = Self.roundedMask(radius: radius)
    }

    /// A stretchable rounded rectangle: only the corners keep their shape.
    private static func roundedMask(radius: CGFloat) -> NSImage? {
        guard radius > 0 else { return nil }
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func open(_ query: String) {
        guard isServerRunning() else { return }
        guard let url = LinkMatcher.url(for: query, base: baseURL()) else { return }
        hide()
        BrowserOpener.open(url, note: note)
    }

    /// Fetches the links, unless golink's database is unchanged since the last fetch.
    private func loadLinks() {
        guard isServerRunning() else { return }
        // Stamp before fetching, so a change made mid-fetch is caught next time.
        let stamp = DatabaseStamp.current()
        if let stamp, stamp == lastStamp, let lastFetch, Date().timeIntervalSince(lastFetch) < Self.maxCacheAge {
            return
        }
        fetchGeneration += 1
        let generation = fetchGeneration
        let url = ServerConfig.localURL.appendingPathComponent(".export")
        Task {
            guard let (data, _) = try? await session.data(from: url) else { return }
            // A newer fetch started meanwhile; let that one win.
            guard generation == fetchGeneration else { return }
            lastStamp = stamp
            lastFetch = Date()
            // lastExport is only set once the links are showing, so a fetch
            // dropped below never makes a later one skip the same data.
            guard data != lastExport else { return }
            // Off the main thread; the old links stay visible until this finishes.
            let previous = model.search
            let search = await Task.detached(priority: .userInitiated) {
                LinkSearch(LinkMatcher.parseExport(data), reusing: previous)
            }.value
            guard generation == fetchGeneration else { return }
            model.replace(search: search)
            lastExport = data
        }
    }

    // MARK: - Layout

    private func height(rows: Int, message: String?) -> CGFloat {
        var h = LauncherView.fieldHeight + model.theme.headerHeight
        if message != nil { h += LauncherView.messageHeight }
        if rows > 0 { h += LauncherView.listPadding * 2 + CGFloat(rows) * LauncherView.rowHeight }
        return h
    }

    /// Keeps the top edge in place as the list grows and shrinks.
    private func resize(rows: Int, message: String?) {
        var frame = panel.frame
        let newHeight = height(rows: rows, message: message)
        frame.origin.y += frame.height - newHeight
        frame.size = NSSize(width: Self.width, height: newHeight)
        panel.setFrame(frame, display: true)
        // The shadow follows the window's shape, which changed.
        panel.invalidateShadow()
    }

    /// Centers the box near the top of the screen the pointer is on.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let h = height(rows: model.rowCount, message: model.message)
        let top = visible.maxY - visible.height * 0.22
        panel.setFrame(NSRect(x: visible.midX - Self.width / 2, y: top - h, width: Self.width, height: h),
                       display: false)
    }
}

/// Modification time and size of golink's database and its write-ahead log.
struct DatabaseStamp: Equatable {
    private struct File: Equatable {
        let seconds: Int
        let nanoseconds: Int
        let size: Int64
    }

    private let database: File
    private let log: File?

    static func current(at url: URL = Paths.database) -> DatabaseStamp? {
        func read(_ path: String) -> File? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return File(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size)
        }
        guard let database = read(url.path) else { return nil }
        return DatabaseStamp(database: database, log: read(url.path + "-wal"))
    }
}

/// A borderless panel that takes typing without bringing Hop to the front.
final class LauncherPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: LauncherController.width, height: LauncherView.fieldHeight),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

@MainActor
final class LauncherModel: ObservableObject {
    @Published var query = "" { didSet { update() } }
    @Published private(set) var results: [Link] = []
    /// The typed name, when no link has it yet, for the "Create" row.
    @Published private(set) var createName: String?
    /// Suggestions plus the create row. Set once per update, after both, so
    /// the panel resizes once per keystroke.
    @Published private(set) var rowCount = 0
    /// The highlighted suggestion; nil means Return opens exactly what's typed.
    @Published var selection: Int?
    @Published var message: String?
    @Published var theme = LauncherTheme.defaultTheme
    /// How each result matched, in the same order as `results`.
    private(set) var tiers: [MatchTier] = []
    private(set) var search = LinkSearch()
    weak var field: NSTextField?

    /// Swaps in freshly fetched links, prepared for searching. Keeps the
    /// highlighted row if it's still listed, so a refresh doesn't move it.
    func replace(search: LinkSearch) {
        enum Picked { case none, link(String), create }
        let picked: Picked
        switch selection {
        case nil: picked = .none
        case let i? where results.indices.contains(i): picked = .link(results[i].short)
        case _?: picked = .create
        }
        self.search = search
        update()
        switch picked {
        case .none:
            selection = nil
        case .link(let short):
            if let i = results.firstIndex(where: { $0.short == short }) { selection = i }
        case .create:
            if createName != nil { selection = createIndex }
        }
    }

    private func update() {
        let name = LinkMatcher.split(query).name
        var matches = search.search(query, limit: Self.maxRows)
        // Offer to create the typed name unless a link already has it, or
        // golink wouldn't take it. An exact name always ranks first, so
        // checking the top match is enough.
        let typed = LinkMatcher.normalize(name)
        let exists = matches.first.map { LinkMatcher.normalize($0.link.short) == typed } ?? false
        let create = exists || !LinkMatcher.isValidName(name) ? nil : name
        if create != nil, matches.count == Self.maxRows { matches.removeLast() }

        tiers = matches.map(\.tier)
        results = matches.map(\.link)
        createName = create
        // Pick the best match, so a typo like "sdy" still opens syde, or the
        // create row when nothing matched. Up arrow clears the selection to
        // open exactly what was typed.
        if let first = tiers.first, first != .mostUsed {
            selection = 0
        } else if create != nil {
            selection = createIndex
        } else {
            selection = nil
        }
        rowCount = results.count + (create == nil ? 0 : 1)
    }

    /// The suggestions and the create row, together.
    static let maxRows = 6
    /// The create row sits after the suggestions.
    var createIndex: Int { results.count }

    /// What Return opens.
    var target: String {
        guard let selection, results.indices.contains(selection) else { return query }
        return LinkMatcher.completing(query, with: results[selection])
    }

    func moveDown() {
        guard rowCount > 0 else { return }
        selection = min((selection ?? -1) + 1, rowCount - 1)
    }

    func moveUp() {
        guard let current = selection else { return }
        selection = current == 0 ? nil : current - 1
    }

    /// Fills in the highlighted (or first) suggestion's name.
    func complete() {
        let index = selection.flatMap { results.indices.contains($0) ? $0 : nil } ?? 0
        guard results.indices.contains(index) else { return }
        query = LinkMatcher.completing(query, with: results[index])
    }
}

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    let onOpen: (String) -> Void
    let onCancel: () -> Void

    static let fieldHeight: CGFloat = 54
    static let messageHeight: CGFloat = 34
    static let rowHeight: CGFloat = 40
    static let listPadding: CGFloat = 6

    static let cornerRadius: CGFloat = 12

    private var theme: LauncherTheme { model.theme }

    var body: some View {
        VStack(spacing: 0) {
            if theme == .retro { RetroTitleBar(close: onCancel) }

            HStack(spacing: 2) {
                Text("\(ServerConfig.linkHost)/")
                    .font(theme.font(size: theme.fieldFontSize, weight: .medium))
                    .foregroundStyle(theme.prefixStyle)
                    .shadow(color: theme.glow ?? .clear, radius: 6)
                QueryField(text: $model.query, model: model, theme: theme, onCommand: handle)
                    .shadow(color: theme == .terminal ? theme.glow ?? .clear : .clear, radius: 4)
                    // Drawn here rather than by the text field, which places it too high in some fonts.
                    .overlay(alignment: .leading) {
                        if model.query.isEmpty {
                            Text("link name")
                                .font(theme.font(size: theme.fieldFontSize))
                                .foregroundStyle(Color(nsColor: theme.placeholderColor))
                                .padding(.leading, 2)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(.horizontal, 18)
            .frame(height: Self.fieldHeight)
            .background { if theme == .retro { RetroWell().padding(.horizontal, 8).padding(.vertical, 9) } }

            if let message = model.message {
                ThemeDivider(theme: theme)
                Text(message)
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.messageStyle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .frame(height: Self.messageHeight - 1)
            }

            if model.rowCount > 0 {
                ThemeDivider(theme: theme)
                VStack(spacing: 0) {
                    ForEach(Array(model.results.enumerated()), id: \.offset) { index, link in
                        row(link, tier: model.tiers.indices.contains(index) ? model.tiers[index] : .mostUsed,
                            selected: model.selection == index)
                            .contentShape(Rectangle())
                            .onHover { if $0 { model.selection = index } }
                            .onTapGesture { onOpen(LinkMatcher.completing(model.query, with: link)) }
                    }
                    if let name = model.createName {
                        let index = model.createIndex
                        createRow(name, selected: model.selection == index)
                            .contentShape(Rectangle())
                            .onHover { if $0 { model.selection = index } }
                            .onTapGesture { onOpen(model.query) }
                    }
                }
                .padding(Self.listPadding)
                .background { if theme == .retro { RetroWell().padding(4) } }
            }
        }
        .frame(width: LauncherController.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { if !theme.isPlain { ThemeBackdrop(theme: theme) } }
    }

    private func row(_ link: Link, tier: MatchTier, selected: Bool) -> some View {
        let marks = LinkMatcher.highlight(model.query, link, tier: tier)
        return HStack(spacing: 12) {
            Text(Self.underlined("\(ServerConfig.linkHost)/", link.short, at: marks.name))
                .font(theme.font(size: 14, weight: .medium))
                .foregroundStyle(theme.shortStyle(selected: selected))
                .shadow(color: !selected ? theme.glow?.opacity(0.5) ?? .clear : .clear, radius: 3)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(Self.underlined(link.long, range: marks.address))
                .font(theme.font(size: 12))
                .foregroundStyle(theme.longStyle(selected: selected))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background { if selected { ThemeHighlight(theme: theme) } }
        .overlay(alignment: .bottom) {
            if theme == .paper {
                Rectangle().fill(LauncherTheme.Paper.rule.opacity(0.35)).frame(height: 1)
            }
        }
    }

    /// Opens the typed name as is; golink shows its new-link form for a name it doesn't know.
    private func createRow(_ name: String, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Text("+ Create \(ServerConfig.linkHost)/\(name)")
                .font(theme.font(size: 14, weight: .medium))
                .foregroundStyle(theme.shortStyle(selected: selected))
                .shadow(color: !selected ? theme.glow?.opacity(0.5) ?? .clear : .clear, radius: 3)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            Text("new link")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.longStyle(selected: selected))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background { if selected { ThemeHighlight(theme: theme) } }
        .overlay(alignment: .bottom) {
            if theme == .paper {
                Rectangle().fill(LauncherTheme.Paper.rule.opacity(0.35)).frame(height: 1)
            }
        }
    }

    /// The name after `prefix`, with the letters at `positions` underlined.
    static func underlined(_ prefix: String, _ name: String, at positions: [Int]) -> AttributedString {
        var text = AttributedString(prefix)
        let marked = Set(positions)
        for (i, ch) in name.enumerated() {
            var piece = AttributedString(String(ch))
            if marked.contains(i) { piece.underlineStyle = .single }
            text += piece
        }
        return text
    }

    /// The address with the matched part underlined.
    static func underlined(_ address: String, range: Range<String.Index>?) -> AttributedString {
        guard let range else { return AttributedString(address) }
        var text = AttributedString(address[..<range.lowerBound])
        var match = AttributedString(address[range])
        match.underlineStyle = .single
        text += match
        text += AttributedString(address[range.upperBound...])
        return text
    }

    private func handle(_ command: QueryField.Command) -> Bool {
        switch command {
        case .up: model.moveUp()
        case .down: model.moveDown()
        case .complete:
            guard !model.results.isEmpty else { return false }
            model.complete()
        case .submit: onOpen(model.target)
        case .cancel: onCancel()
        }
        return true
    }
}

/// A plain text field that reports arrow keys, Tab, Return and Esc.
struct QueryField: NSViewRepresentable {
    enum Command { case up, down, complete, submit, cancel }

    @Binding var text: String
    let model: LauncherModel
    let theme: LauncherTheme
    let onCommand: (Command) -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        model.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.theme != theme {
            context.coordinator.theme = theme
            style(field)
        }
        if field.stringValue != text {
            field.stringValue = text
            // Keep the cursor at the end after a completion.
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
    }

    private func style(_ field: NSTextField) {
        field.font = theme.nsFont(size: theme.fieldFontSize)
        field.textColor = theme.textColor
        (field.currentEditor() as? NSTextView)?.insertionPointColor = caretColor
    }

    var caretColor: NSColor { theme.caretColor }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QueryField
        var theme: LauncherTheme?

        func controlTextDidBeginEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            (field.currentEditor() as? NSTextView)?.insertionPointColor = parent.caretColor
        }

        init(parent: QueryField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onCommand(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.onCommand(.complete)
            case #selector(NSResponder.insertNewline(_:)): return parent.onCommand(.submit)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onCommand(.cancel)
            default: return false
            }
        }
    }
}
