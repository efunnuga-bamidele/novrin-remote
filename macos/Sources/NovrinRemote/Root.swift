import NovrinUI
import RemoteCore
import SwiftUI

struct RootView: View {
    @Bindable var navigation: Navigation
    let around: Surroundings
    @State private var hidden: String?

    private var sections: [AppSection] {
        [
            AppSection("computers", "My computers", emblem: .remote, palette: .pink),
            AppSection("this", "This computer", emblem: .thisComputer, palette: .pink),
            AppSection("settings", "Settings", emblem: .settings, palette: .pink, atBottom: true),
        ]
    }

    var body: some View {
        ZStack {
            Group {
                if let m = navigation.live {
                    SessionPage(model: m, navigation: navigation).id(m.id)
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
        if let n = host.notice { Banner(symbol: "hand.raised.fill", title: n) { Button("Dismiss") { host.notice = nil } } }
        if let n = host.news { Banner(symbol: "info.circle.fill", title: n) { Button("Dismiss") { host.news = nil } } }
        if let m = navigation.message { Banner(symbol: "info.circle.fill", title: m) { Button("Dismiss") { navigation.message = nil } } }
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
            Pane(title: "Connect from anywhere") { MeetingRow(host: navigation.host) }
            Pane(title: "What is kept") {
                Note("On this Mac: the names and addresses of your computers, the meeting point with its key, the devices that may see it, and the last 200 connections with who, when and how long. The keys for your computers are in the Keychain.")
                Note("Never written down: keys you type, text, the clipboard and pictures. Your computers talk to each other directly or, if you connect from anywhere, through the meeting point, which cannot read any of it.")
            }
            Pane(title: "About") {
                SettingRow("Novrin Remote", note: "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "not packaged"). For your own computers only: there is no hidden mode.") { EmptyView() }
            }
        }
        .onAppear { around.look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in around.look() }
    }
}

/// Shows the meeting point without its key, and changes it only as a whole.
struct MeetingRow: View {
    let host: HostModel
    @State private var isChanging = false
    @State private var isBusy = false
    @State private var typed = ""
    @State private var problem: String?
    static func shown(_ m: MeetingPoint?) -> String { m.map { $0.relay + ($0.typed == $0.relay ? "" : " (with a key)") } ?? "None" }

    var body: some View {
        SettingRow("Meeting point", note: "\(Self.shown(host.computers.meeting))\nOnly needed to connect from anywhere. Use the same one on all your computers.") {
            if !isChanging { Button("Change…") { (typed, problem, isChanging) = ("", nil, true) }.buttonStyle(.chip).accessibilityLabel("Change the meeting point") }
        }
        if isChanging {
            VStack(alignment: .leading, spacing: 12) {
                MeetingField(text: $typed).onSubmit { if !typed.allSatisfy(\.isWhitespace) { save(typed) } }
                Trouble(text: problem)
                HStack(spacing: 10) {
                    Button("Cancel") { isChanging = false }
                    Button("Save") { save(typed) }.disabled(typed.allSatisfy(\.isWhitespace)).accessibilityLabel("Save the meeting point")
                    if host.computers.meeting != nil { Button("Remove") { save("") }.accessibilityLabel("Remove the meeting point") }
                }
                .buttonStyle(.chip).disabled(isBusy)
            }
            .frame(maxWidth: 380, alignment: .leading)
        }
    }
    private func save(_ new: String) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            do { try await host.setMeeting(new); (isChanging, problem) = (false, nil) } catch { problem = error.localizedDescription }
            isBusy = false
        }
    }
}
