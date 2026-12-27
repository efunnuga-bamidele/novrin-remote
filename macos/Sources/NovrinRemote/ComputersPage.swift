import NovrinUI
import RemoteCore
import SwiftUI

struct ComputersPage: View {
    let navigation: Navigation
    private var computers: Computers { navigation.computers }

    var body: some View {
        if computers.list.isEmpty {
            IntroPage(.remote, title: "Remote", tagline: "See, control and wake your own computers.", features: ["On the other computer, open Novrin Remote and turn it on", "Press Show a Code, then type its address and the code here. A code of 16 characters is enough alone"]) { PairForm(navigation: navigation) }
        } else {
            Scroll(title: "My computers") {
                ForEach(computers.list) { card($0) }
                Button("Add a Computer…") { navigation.ask(.pairAnother(address: "", again: false)) }.buttonStyle(.chip)
            }
            .task(id: computers.list.map(\.id)) { await navigation.watch() }
        }
    }

    private func card(_ c: Computer) -> some View {
        let s = state(c)
        return Pane {
            HStack(spacing: 14) {
                Image(systemName: c.isWaker ? "wifi.router" : c.system == "mac" ? "desktopcomputer" : "pc").font(.system(size: 24, weight: .light)).frame(width: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(c.name).font(.system(size: 16, weight: .semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Note("\(Self.system(c)), \(c.address.label)")
                }
                Spacer(minLength: 8)
                StateWord(level: s.level, word: s.word)
            }
            if let why = s.why { Note(why) }
            HStack(spacing: 10) {
                if let p = computers.problems[c.id] {
                    if p == .tokenRefused { Button("Pair Again…") { navigation.askToPairAgain(c) }.accessibilityLabel("Pair again with \(c.name)") }
                } else if !c.isWaker {
                    Button("Connect") { navigation.connect(c.id) }.accessibilityLabel("Connect to \(c.name)")
                    if s.level != .ok { Button("Wake") { navigation.wake(c.id) }.disabled(navigation.waking[c.id]?.state == .going).accessibilityLabel("Wake \(c.name)") }
                }
                Spacer()
                Button("Rename…") { navigation.ask(.rename(c.id, name: c.name)) }.accessibilityLabel("Rename \(c.name)")
                Button("Address…") { navigation.askToMove(c) }.accessibilityLabel("Change the address of \(c.name)")
                Button("Forget…") { navigation.ask(.forget(c.id, name: c.name)) }.accessibilityLabel("Forget \(c.name)")
            }
            .buttonStyle(.chip)
            if let w = navigation.waking[c.id] { Divider(); steps(w, c) }
        }
    }

    @ViewBuilder private func steps(_ w: Waking, _ c: Computer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(w.steps) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    switch s.mark {
                    case .going: Image(systemName: "clock").foregroundStyle(Tone.secondary).accessibilityLabel("Going on")
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.pink.bright).accessibilityLabel("Done")
                    case .failed: Image(systemName: "xmark.circle").foregroundStyle(Tone.warning).accessibilityLabel("Failed")
                    }
                    Text(s.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            switch w.state {
            case .failed(let why): Trouble(text: why)
            case .stopped: Note("Stopped.")
            default: EmptyView()
            }
            HStack(spacing: 10) {
                switch w.state {
                case .going: Button("Stop") { w.stop() }
                case .awake: Button("Connect") { navigation.connect(c.id) }; Button("Close") { navigation.dismissWaking(c.id) }
                default: Button("Close") { navigation.dismissWaking(c.id) }
                }
                ForEach(w.unknownTo) { h in Button("Let \(h.name) Wake It…") { navigation.ask(.remember(c.id, name: c.name, on: h.id, waker: h.name)) } }
            }
            .buttonStyle(.chip)
        }
    }

    static func system(_ c: Computer) -> String { ["mac": "Mac", "windows": "Windows", "linux": "Linux", "waker": "Waker: wakes your other computers"][c.system] ?? "Computer" }
    /// What is known, and no more: from here, asleep, off and "not turned on in Novrin Remote" look the same.
    private func state(_ c: Computer) -> (level: Level, word: String, why: String?) {
        switch computers.problems[c.id] {
        case .otherCertificate: return (.warning, "Another computer answered", "\(Problem.otherCertificate.text) If you set it up anew, forget it here and pair again.")
        case .some(let p): return (.warning, "Pair again", p.text)
        case nil: break
        }
        return switch navigation.reach[c.id] {
        case nil, .looking: (.asking, "Looking", nil)
        case .ready: (.ok, "Ready", nil)
        case .away(.notReached) where !c.isWaker && !c.macs.isEmpty: (.quiet, "Asleep or off", "It does not answer. If it is on, look whether it lets your devices see it. Unless they may connect to it from anywhere, this Mac has to be in the same network or VPN.")
        case .away(let p): (.warning, "Not reached", p.text)
        }
    }
}
