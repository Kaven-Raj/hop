import AppKit
import Combine
import SwiftUI

/// The box the launcher shortcut opens: type a link name, press Return, and
/// it opens in the default browser.
@MainActor
final class LauncherController: NSObject, NSWindowDelegate {
    private let model = LauncherModel()
    private let panel: LauncherPanel
    private let baseURL: () -> URL
    private let isServerRunning: () -> Bool
    private let note: (String) -> Void
    private var cancellables: Set<AnyCancellable> = []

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

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true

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

        model.$results.combineLatest(model.$message)
            .sink { [weak self] results, message in self?.resize(rows: results.count, message: message) }
            .store(in: &cancellables)
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        model.query = ""
        model.message = isServerRunning() ? nil : "Hop's server isn't running. Start it from the menu bar."
        position()
        panel.makeKeyAndOrderFront(nil)
        if let field = model.field { panel.makeFirstResponder(field) }
        loadLinks()
    }

    func hide() {
        panel.orderOut(nil)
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

    private func loadLinks() {
        guard isServerRunning() else { return }
        let url = ServerConfig.localURL.appendingPathComponent(".export")
        Task {
            guard let (data, _) = try? await session.data(from: url) else { return }
            model.links = LinkMatcher.parseExport(data)
        }
    }

    // MARK: - Layout

    private func height(rows: Int, message: String?) -> CGFloat {
        var h = LauncherView.fieldHeight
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
    }

    /// Centers the box near the top of the screen the pointer is on.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let h = height(rows: model.results.count, message: model.message)
        let top = visible.maxY - visible.height * 0.22
        panel.setFrame(NSRect(x: visible.midX - Self.width / 2, y: top - h, width: Self.width, height: h),
                       display: false)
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
    /// The highlighted suggestion; nil means Return opens exactly what's typed.
    @Published var selection: Int?
    @Published var message: String?
    var links: [Link] = [] { didSet { update() } }
    weak var field: NSTextField?

    private func update() {
        results = LinkMatcher.suggestions(for: query, in: links)
        if let first = results.first, LinkMatcher.completes(query, to: first) {
            selection = 0
        } else {
            selection = nil
        }
    }

    /// What Return opens.
    var target: String {
        guard let selection, results.indices.contains(selection) else { return query }
        return LinkMatcher.completing(query, with: results[selection])
    }

    func moveDown() {
        guard !results.isEmpty else { return }
        selection = min((selection ?? -1) + 1, results.count - 1)
    }

    func moveUp() {
        guard let current = selection else { return }
        selection = current == 0 ? nil : current - 1
    }

    /// Fills in the highlighted (or first) suggestion's name.
    func complete() {
        guard let link = selection.map({ results[$0] }) ?? results.first else { return }
        query = LinkMatcher.completing(query, with: link)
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text("\(ServerConfig.linkHost)/")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
                QueryField(text: $model.query, model: model, onCommand: handle)
            }
            .padding(.horizontal, 18)
            .frame(height: Self.fieldHeight)

            if let message = model.message {
                Divider()
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .frame(height: Self.messageHeight - 1)
            }

            if !model.results.isEmpty {
                Divider()
                VStack(spacing: 0) {
                    ForEach(Array(model.results.enumerated()), id: \.offset) { index, link in
                        row(link, selected: model.selection == index)
                            .contentShape(Rectangle())
                            .onHover { if $0 { model.selection = index } }
                            .onTapGesture { onOpen(LinkMatcher.completing(model.query, with: link)) }
                    }
                }
                .padding(Self.listPadding)
            }
        }
        .frame(width: LauncherController.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ link: Link, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(ServerConfig.linkHost)/\(link.short)")
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(link.long)
                .font(.system(size: 12))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(selected ? Color.accentColor.opacity(0.3) : Color.clear)
        )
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
    let onCommand: (Command) -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22)
        field.placeholderString = "link name"
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        model.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
            // Keep the cursor at the end after a completion.
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QueryField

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
