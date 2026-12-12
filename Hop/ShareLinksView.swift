import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Opens and reuses Hop's ordinary windows (Share Links, Import Links).
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private var windows: [String: NSWindow] = [:]

    func show<Content: View>(id: String, title: String, size: NSSize, resizable: Bool = true,
                             @ViewBuilder content: () -> Content) {
        if let window = windows[id] {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: resizable ? [.titled, .closable, .resizable, .miniaturizable]
                                                   : [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        if resizable { window.contentMinSize = NSSize(width: 460, height: 320) }
        window.contentViewController = NSHostingController(rootView: content())
        window.setContentSize(size)
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.delegate = self
        window.center()
        windows[id] = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close(id: String) {
        windows[id]?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let id = (notification.object as? NSWindow)?.identifier?.rawValue else { return }
        windows[id] = nil
    }
}

extension UTType {
    static let hopLinks = UTType(exportedAs: "com.hop.links", conformingTo: .json)
}

// MARK: - Share

@MainActor
final class ShareLinksModel: ObservableObject {
    enum Phase { case loading, failed(String), ready }

    @Published var phase = Phase.loading
    @Published var links: [Link] = []
    @Published var selected = Set<String>()
    @Published var search = ""

    private let client = GolinkClient()

    var visible: [Link] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return links }
        return links.filter { $0.short.lowercased().contains(q) || $0.long.lowercased().contains(q) }
    }

    var chosen: [LinkFile.Entry] {
        links.filter { selected.contains($0.short) }.map { LinkFile.Entry(short: $0.short, long: $0.long) }
    }

    var allVisibleSelected: Bool {
        !visible.isEmpty && visible.allSatisfy { selected.contains($0.short) }
    }

    func toggleAllVisible() {
        if allVisibleSelected {
            visible.forEach { selected.remove($0.short) }
        } else {
            visible.forEach { selected.insert($0.short) }
        }
    }

    func load(serverRunning: Bool) async {
        guard serverRunning else {
            phase = .failed("Hop's server isn't running. Start it from the menu bar, then try again.")
            return
        }
        phase = .loading
        do {
            links = try await client.links().sorted { $0.short.localizedStandardCompare($1.short) == .orderedAscending }
            phase = .ready
        } catch {
            phase = .failed("Couldn't read your links: \(error.localizedDescription)")
        }
    }

    /// Writes the chosen links to a file for the share menu to send.
    func temporaryFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Hop Share", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(LinkFile.suggestedName(for: chosen))
        try LinkFile(links: chosen).encoded().write(to: url, options: .atomic)
        return url
    }

    func save(from window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.hopLinks]
        panel.nameFieldStringValue = LinkFile.suggestedName(for: chosen)
        panel.canCreateDirectories = true
        let entries = chosen
        let write: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try LinkFile(links: entries).encoded().write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: write) } else { write(panel.runModal()) }
    }
}

struct ShareLinksView: View {
    @StateObject var model: ShareLinksModel
    let serverRunning: () -> Bool
    @State private var window: NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                VStack(spacing: 12) {
                    Text(message).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await model.load(serverRunning: serverRunning()) } }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                content
            }
        }
        .background(WindowReader(window: $window))
        .task { await model.load(serverRunning: serverRunning()) }
    }

    @ViewBuilder private var content: some View {
        if model.links.isEmpty {
            Text("You don't have any links yet.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack {
                Toggle(isOn: Binding(get: { model.allVisibleSelected }, set: { _ in model.toggleAllVisible() })) {
                    Text(model.search.isEmpty ? "Select All" : "Select All Matching")
                }
                .toggleStyle(.checkbox)
                Spacer()
                TextField("Search", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
            }
            .padding(12)

            Divider()

            List(model.visible, id: \.short) { link in
                Toggle(isOn: Binding(
                    get: { model.selected.contains(link.short) },
                    set: { if $0 { model.selected.insert(link.short) } else { model.selected.remove(link.short) } }
                )) {
                    LinkRow(short: link.short, long: link.long)
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Text(model.selected.isEmpty ? "Choose the links to share."
                                            : "\(model.selected.count) of \(model.links.count) selected")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save…") { model.save(from: window) }
                    .disabled(model.selected.isEmpty)
                ShareButton(isEnabled: !model.selected.isEmpty) { try model.temporaryFile() }
                    .frame(width: 90, height: 24)
            }
            .padding(12)
        }
    }
}

/// "hop/name" over its full URL.
struct LinkRow: View {
    let short: String
    let long: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(ServerConfig.linkHost)/\(short)").fontWeight(.medium)
            Text(long)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(long)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// An AppKit button that shows the share menu (AirDrop, Messages, Mail…) for a file.
struct ShareButton: NSViewRepresentable {
    let isEnabled: Bool
    let makeFile: () throws -> URL

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share…", target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.isEnabled = isEnabled
        context.coordinator.makeFile = makeFile
    }

    func makeCoordinator() -> Coordinator { Coordinator(makeFile: makeFile) }

    final class Coordinator: NSObject {
        var makeFile: () throws -> URL

        init(makeFile: @escaping () throws -> URL) { self.makeFile = makeFile }

        @objc func share(_ sender: NSButton) {
            do {
                let url = try makeFile()
                NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// Finds the NSWindow a SwiftUI view is in, for sheets.
struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window !== view.window { DispatchQueue.main.async { window = view.window } }
    }
}
