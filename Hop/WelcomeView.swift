import SwiftUI

/// Shown the first time Hop opens, and from the menu: the few things to do
/// and know to get going.
struct WelcomeView: View {
    @ObservedObject var server: ServerController
    @ObservedObject var setup: SetupManager
    @ObservedObject var loginItem: LoginItem
    let app: AppDelegate
    let close: () -> Void

    static let size = NSSize(width: 480, height: 480)

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: "hare.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                Text("Welcome to Hop").font(.title2.weight(.semibold))
                Text("Short links like \(ServerConfig.linkHost)/docs, kept on your Mac.")
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)
            .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 18) {
                step(1, "Finish setup",
                     "So \(ServerConfig.linkHost)/ works in your browser. Asks for your password once.",
                     done: setup.isComplete) {
                    if setup.isComplete {
                        Button("Open \(ServerConfig.linkHost)/") {
                            BrowserOpener.open(setup.serverURL) { server.log.note($0) }
                        }
                    } else {
                        Button(setup.needsRepair ? "Repair Setup…" : "Finish Setup…") { app.finishSetup() }
                            .disabled(server.state != .running)
                    }
                }

                step(2, "Add a link",
                     "Open \(ServerConfig.linkHost)/, give a URL a short name, then type \(ServerConfig.linkHost)/name. In Safari, add a slash: \(ServerConfig.linkHost)/name/.")

                step(3, "Open links from anywhere",
                     "\(app.launcherShortcut?.instruction ?? "Choose Open Link… in the menu") and type a name. Change its look under Launcher Theme in the menu.")

                step(4, "Share with friends",
                     "Share Links… in the menu sends your links as a .hop file. Opening one imports it.")
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 16)

            Divider()

            HStack {
                Toggle("Open Hop at login", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { app.setOpenAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                Spacer()
                Text("Hop lives in the menu bar.").foregroundStyle(.secondary)
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func step(_ number: Int, _ title: String, _ detail: String, done: Bool = false,
                      @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor.opacity(0.15))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tint)
                }
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                action()
            }
            Spacer(minLength: 0)
        }
    }
}
