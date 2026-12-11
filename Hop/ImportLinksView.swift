import AppKit
import SwiftUI

@MainActor
final class ImportLinksModel: ObservableObject {
    enum Phase: Equatable { case loading, failed(String), ready, importing, done(String) }

    @Published var phase = Phase.loading
    @Published var items: [ImportItem] = []

    let fileURL: URL
    private let client = GolinkClient()
    private let waitForServer: () async -> Bool
    private let note: (String) -> Void

    init(fileURL: URL, waitForServer: @escaping () async -> Bool, note: @escaping (String) -> Void) {
        self.fileURL = fileURL
        self.waitForServer = waitForServer
        self.note = note
    }

    var newItems: [ImportItem] { items.filter { $0.kind == .new } }
    var conflicts: [ImportItem] { items.filter { if case .conflict = $0.kind { true } else { false } } }
    var unchanged: [ImportItem] { items.filter { $0.kind == .same } }
    var invalid: [ImportItem] { items.filter { if case .invalid = $0.kind { true } else { false } } }

    var addCount: Int { newItems.filter(\.include).count }
    var replaceCount: Int { conflicts.filter(\.include).count }

    var summary: String {
        var parts: [String] = []
        parts.append("adds \(addCount)")
        if replaceCount > 0 { parts.append("replaces \(replaceCount)") }
        let skipped = items.count - addCount - replaceCount
        if skipped > 0 { parts.append("skips \(skipped)") }
        return "Importing " + parts.joined(separator: ", ")
    }

    func binding(for item: ImportItem) -> Binding<Bool> {
        Binding(
            get: { self.items.first { $0.id == item.id }?.include ?? false },
            set: { value in
                if let i = self.items.firstIndex(where: { $0.id == item.id }) { self.items[i].include = value }
            }
        )
    }

    func load() async {
        phase = .loading
        let entries: [LinkFile.Entry]
        do {
            let accessing = fileURL.startAccessingSecurityScopedResource()
            defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= LinkFile.maxFileSize else { throw LinkFile.ReadError.tooLarge }
            entries = try LinkFile.read(Data(contentsOf: fileURL))
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        guard await waitForServer() else {
            phase = .failed("Hop's server isn't running. Start it from the menu bar, then open the file again.")
            return
        }
        do {
            items = LinkImport.plan(entries, existing: try await client.links())
            phase = .ready
        } catch {
            phase = .failed("Couldn't read your links: \(error.localizedDescription)")
        }
    }

    func runImport() async {
        phase = .importing
        var added = 0, replaced = 0
        var failures: [String] = []
        for item in items where item.include && item.isActionable {
            do {
                try await client.save(item.entry)
                if item.kind == .new { added += 1 } else { replaced += 1 }
            } catch {
                failures.append("\(ServerConfig.linkHost)/\(item.entry.short): \(error.localizedDescription)")
            }
        }
        note("Imported links from \(fileURL.lastPathComponent): added \(added), replaced \(replaced), failed \(failures.count)")
        var message = "Added \(added) link\(added == 1 ? "" : "s")"
        if replaced > 0 { message += " and replaced \(replaced)" }
        message += "."
        if !failures.isEmpty {
            message += "\n\nCouldn't import \(failures.count):\n" + failures.joined(separator: "\n")
        }
        phase = .done(message)
    }
}

struct ImportLinksView: View {
    @StateObject var model: ImportLinksModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .loading, .importing:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                finished(title: "Couldn't import \(model.fileURL.lastPathComponent)", message: message)
            case .done(let message):
                finished(title: "Import finished", message: message)
            case .ready:
                preview
            }
        }
        .task { await model.load() }
    }

    private func finished(title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.headline)
            ScrollView {
                Text(message).multilineTextAlignment(.center).textSelection(.enabled)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: 200)
            Button("Done", action: close).keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var preview: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Links in \(model.fileURL.lastPathComponent)").font(.headline)
                Text("Check where each link goes before importing. Only import links from people you trust.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            Divider()

            List {
                if !model.newItems.isEmpty {
                    Section("New") {
                        ForEach(model.newItems) { item in
                            Toggle(isOn: model.binding(for: item)) {
                                LinkRow(short: item.entry.short, long: item.entry.long)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                if !model.conflicts.isEmpty {
                    Section("You already have a link with this name") {
                        ForEach(model.conflicts) { item in
                            HStack(alignment: .top) {
                                if case .conflict(let existing) = item.kind {
                                    LinkRow(short: item.entry.short, long: item.entry.long,
                                            detail: "Yours: \(existing)")
                                }
                                Spacer()
                                Picker("", selection: model.binding(for: item)) {
                                    Text("Keep Mine").tag(false)
                                    Text("Replace").tag(true)
                                }
                                .labelsHidden()
                                .fixedSize()
                            }
                        }
                    }
                }
                if !model.unchanged.isEmpty {
                    Section("Already have these") {
                        ForEach(model.unchanged) { item in
                            LinkRow(short: item.entry.short, long: item.entry.long).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.invalid.isEmpty {
                    Section("Can't import") {
                        ForEach(model.invalid) { item in
                            if case .invalid(let reason) = item.kind {
                                LinkRow(short: item.entry.short, long: item.entry.long, detail: reason)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Text(model.summary).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Import") { Task { await model.runImport() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.addCount + model.replaceCount == 0)
            }
            .padding(12)
        }
    }
}
