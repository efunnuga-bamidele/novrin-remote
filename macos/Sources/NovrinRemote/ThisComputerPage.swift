import CoreImage.CIFilterBuiltins
import NovrinUI
import RemoteCore
import SwiftUI

struct ThisComputerPage: View {
    let navigation: Navigation
    let around: Surroundings
    @State private var copied: String?
    @State private var showsAll = false
    private var host: HostModel { navigation.host }

    var body: some View {
        let s = host.status
        Scroll(title: "This computer") {
            if let d = host.damage {
                Pane(title: "Pair your devices again") {
                    Trouble(text: d)
                    Button("Dismiss") { host.damage = nil }.buttonStyle(.chip)
                }
            }
            if let v = s.viewer {
                Pane {
                    SettingRow("\(v.name) sees this screen", note: "Since \(v.since.formatted(date: .omitted, time: .shortened)).") {
                        Button("Disconnect") { Task { await host.disconnect() } }.buttonStyle(.chip).background(DisconnectPlace())
                    }
                    if !host.noticesLocalInput { Note("macOS does not tell Novrin Remote when you use the mouse or keyboard here yourself, so your own moves do not hold back those of \(v.name). Press Disconnect to be alone.") }
                }
            }
            Pane {
                SettingRow("Let my devices see this computer", note: s.isOn ? "Only paired devices, only from your home network or VPN. While one is connected, a sign stays on every screen." : "Off. Nothing listens, and nobody can connect.") {
                    Toggle("Let my devices see this computer", isOn: Binding { s.isOn } set: { host.turn(on: $0) }).toggleStyle(.switch).labelsHidden()
                }
                if s.isOn, let p = s.problem {
                    Trouble(text: p.text)
                    Button("Try Again") { host.turn(on: true) }.buttonStyle(.chip)
                }
            }
            permissions
            if s.isOn, s.port != nil { pairing(s.viewer == nil ? s.code : nil) }
            Pane(title: "Devices") {
                if s.devices.isEmpty { Note("No device is paired with this Mac yet.") }
                ForEach(s.devices) { d in device(d) }
            }
            if !s.wakeTargets.isEmpty {
                Pane(title: "Computers this Mac wakes") {
                    ForEach(s.wakeTargets, id: \.mac) { t in
                        SettingRow(t.name, note: t.mac) { Button("Remove…") { navigation.ask(.removeTarget(t)) }.buttonStyle(.chip).accessibilityLabel("Stop waking \(t.name)") }
                    }
                }
            }
            Pane(title: "Last connections") {
                if s.past.isEmpty { Note("Nobody was connected yet.") }
                ForEach(s.past.prefix(showsAll ? 200 : 5)) { p in
                    HStack {
                        Text(p.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Spacer()
                        Note(Self.words(p, isNow: p.ended == nil && !p.onlyWake && p.id == s.past.first { !$0.onlyWake }?.id && s.viewer != nil))
                    }
                    .accessibilityElement(children: .combine)
                }
                if s.past.count > 5 { Button(showsAll ? "Show Fewer" : "Show All \(s.past.count)") { showsAll.toggle() }.buttonStyle(.chip) }
            }
        }
        .task { while !Task.isCancelled { around.look(); try? await Task.sleep(for: .seconds(2)) } }
    }

    private var permissions: some View {
        Pane(title: "What macOS allows") {
            permission(.screen, "Screen Recording", yes: "Allowed. Your devices can see this screen.", no: "Not allowed yet, so your devices see nothing. Press Allow, then turn on Novrin Remote in the list. macOS may ask you to open the app again.")
            permission(.control, "Accessibility", yes: "Allowed. Your devices can use the mouse and keyboard.", no: "Not allowed yet, so your devices can only look. Press Allow, then turn on Novrin Remote in the list.")
        }
    }
    private func permission(_ p: MacPermission, _ title: String, yes: String, no: String) -> some View {
        let given = around.given.contains(p)
        return SettingRow(title, note: given ? yes : no) {
            if given { StateWord(level: .ok, word: "Allowed") } else { Button(around.asked.contains(p) ? "Open System Settings" : "Allow…") { around.allow(p) }.buttonStyle(.chip).accessibilityLabel("Allow \(title)") }
        }
    }

    private func pairing(_ code: OpenCode?) -> some View {
        Pane(title: "Pair a device") {
            if let code {
                Text(code.shown).font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(.enabled).accessibilityLabel("Code: \(code.code.map(String.init).joined(separator: " "))")
                Note("Scan one of the pictures with the other device, or type the address and the code there. It works once, until \(code.expires.formatted(date: .omitted, time: .shortened)).")
                ForEach(code.links, id: \.text) { l in
                    HStack(spacing: 16) {
                        if let qr = Self.qr(l.text) { Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(width: 148, height: 148).clipShape(.rect(cornerRadius: 10)) }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l.address.label).font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                            Note("The picture and the link hold the address and the code. Show or send them only to your own device.")
                            Button(copied == l.text ? "Copied" : "Copy Link") { around.copy(l.text); copied = l.text }.buttonStyle(.chip).accessibilityLabel("Copy the link with \(l.address.label)")
                        }
                    }
                }
                if code.links.isEmpty { Trouble(text: "This Mac is not in a home network or VPN now, so no device can reach it.") }
                HStack(spacing: 10) { Button("New Code") { host.newCode() }; Button("Cancel the Code") { host.cancelCode() } }.buttonStyle(.chip)
            } else {
                Note("A code lets one device pair with this Mac. It is shown only here and works for ten minutes.")
                Button("Show a Code") { host.newCode() }.buttonStyle(.chip)
            }
        }
    }

    /// Dark on white with a quiet edge of four, as cameras need it.
    static func qr(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        (f.message, f.correctionLevel) = (Data(text.utf8), "M")
        guard let code = f.outputImage else { return nil }
        let all = code.extent.insetBy(dx: -3, dy: -3)
        return CIContext().createCGImage(code.composited(over: CIImage(color: .white).cropped(to: all)), from: all)
    }

    private func device(_ d: Device) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingRow(d.name, note: "\(["mac": "Mac", "windows": "Windows", "linux": "Linux", "android": "Android"][d.kind] ?? "Device"). Last connected: \(d.lastSeen?.formatted(date: .abbreviated, time: .shortened) ?? "never").") {
                Button("Remove…") { navigation.ask(.removeDevice(d)) }.buttonStyle(.chip).accessibilityLabel("Remove \(d.name)")
            }
            HStack(spacing: 18) {
                ForEach(Right.allCases, id: \.self) { r in
                    Toggle(["see": "See the screen", "control": "Use mouse and keyboard", "clipboard": "Share the clipboard"][r.rawValue]!, isOn: Binding { d.rights.contains(r) } set: { host.set(r, $0, for: d) }).toggleStyle(.checkbox)
                }
            }
            .font(.system(size: 13)).accessibilityElement(children: .contain).accessibilityLabel("What \(d.name) may do")
        }
    }

    static func words(_ p: PastConnection, isNow: Bool) -> String {
        let when = p.began.formatted(date: .abbreviated, time: .shortened)
        if p.onlyWake { return "\(when), only to wake a computer" }
        if isNow { return "\(when), connected now" }
        guard let end = p.ended else { return "\(when), the end is not known" }
        let s = max(0, end.timeIntervalSince(p.began))
        return "\(when), " + (s < 60 ? "less than a minute" : Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .wide)))
    }
}
