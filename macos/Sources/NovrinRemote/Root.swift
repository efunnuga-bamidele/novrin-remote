import NovrinUI
import RemoteCore
import SwiftUI

struct RootView: View {
    @Bindable var navigation: Navigation
    let around: Surroundings
    @State private var hidden: String?

    private var sections: [AppSection] {
        let name = navigation.host.status.viewer?.name
        return [
            AppSection("computers", "My computers", emblem: .remote, palette: .pink),
            AppSection("this", name.map { "This computer, seen by \($0)" } ?? "This computer", emblem: .thisComputer, palette: .pink),
            AppSection("settings", "Settings", emblem: .settings, palette: .pink, atBottom: true),
        ]
    }

    var body: some View {
        ZStack {
            Group {
                if let id = navigation.session {
                    SessionPage(computers: navigation.computers, id: id, navigation: navigation).id(id)
                } else {
                    Shell(sections, current: $navigation.section) { id in
                        VStack(spacing: 10) {
                            banners
                            switch id {
                            case "this": ThisComputerPage(navigation: navigation, around: around)
                            case "settings": SettingsPage(navigation: navigation, around: around)
                            default: ComputersPage(navigation: navigation)
                            }
                        }
                    }
                }
            }
            .disabled(navigation.question != nil).accessibilityHidden(navigation.question != nil)
            if let q = navigation.question { QuestionView(question: q, navigation: navigation).foregroundStyle(.white).environment(\.palette, .pink).environment(\.colorScheme, .dark).ignoresSafeArea() }
        }
    }
    @ViewBuilder private var banners: some View {
        let host = navigation.host
        if let t = navigation.computers.trouble, t != hidden { Banner(symbol: "exclamationmark.triangle.fill", title: t) { Button("Dismiss") { hidden = t } } }
        if let p = host.problem { Banner(symbol: "exclamationmark.triangle.fill", title: p) { Button("Dismiss") { host.problem = nil } } }
        if let n = host.news { Banner(symbol: "info.circle.fill", title: n) { Button("Dismiss") { host.news = nil } } }
        if let m = navigation.message { Banner(symbol: "info.circle.fill", title: m) { Button("Dismiss") { navigation.message = nil } } }
    }
}

/// A place holder: the picture page comes here. It sets `navigation.endSession` while its session runs.
struct SessionPage: View {
    let computers: Computers
    let id: UUID
    let navigation: Navigation
    var body: some View {
        ZStack {
            Backdrop(.pink).ignoresSafeArea()
            VStack(spacing: 16) {
                PageHead(computers[id]?.name ?? "The computer", note: "The picture of this computer is not part of this version yet.")
                Button("Disconnect") { Task { await navigation.closeSession() } }.buttonStyle(.chip).keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(.white).environment(\.palette, .pink).environment(\.colorScheme, .dark)
    }
}

struct SettingsPage: View {
    let navigation: Navigation
    let around: Surroundings
    var body: some View {
        Scroll(title: "Settings") {
            Pane(title: "This Mac") {
                SettingRow("Start at login", note: around.loginProblem ?? "Your devices can only see this Mac while Novrin Remote is running. It then waits in the menu bar.") {
                    Toggle("Start at login", isOn: Binding { around.opensAtLogin } set: { around.setLogin($0) }).toggleStyle(.switch).labelsHidden()
                }
            }
            Pane(title: "What is kept") {
                Note("On this Mac: the names and addresses of your computers, the devices that may see it, and the last 200 connections with who, when and how long. The keys for your computers are in the Keychain.")
                Note("Never written down: keys you type, text, the clipboard and pictures. Nothing goes to anybody else; your computers talk to each other directly.")
            }
            Pane(title: "About") {
                SettingRow("Novrin Remote", note: "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "not packaged"). For your own computers only: there is no hidden mode.") { EmptyView() }
            }
        }
        .onAppear { around.look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in around.look() }
    }
}
