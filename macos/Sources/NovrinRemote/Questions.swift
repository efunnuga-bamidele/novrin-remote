import NovrinUI
import RemoteCore
import SwiftUI

/// A text field with its name above it.
struct Field: View {
    let title: String, example: String
    @Binding var text: String
    var hint: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium)).accessibilityHidden(true)
            TextField(title, text: $text, prompt: Text(example)).textFieldStyle(.roundedBorder).autocorrectionDisabled().accessibilityLabel(title).accessibilityHint(hint ?? "")
            if let hint { Note(hint).accessibilityHidden(true) }
        }
    }
}
struct Trouble: View {
    let text: String?
    var body: some View { if let text { Label(text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Tone.failure).fixedSize(horizontal: false, vertical: true) } }
}

/// Always empty at first: what is set may hold a key, and that is never shown.
struct MeetingField: View {
    @Binding var text: String
    var body: some View { Field(title: "Address of the meeting point", example: "wss://meet.example.org", text: $text) }
}

/// The address and code, or the link, that the other computer shows.
struct PairForm: View {
    let navigation: Navigation
    var prefilled = ""
    var cancel: (() -> Void)?
    @State private var address = ""
    @State private var code = ""
    @State private var meeting = ""
    @FocusState private var isTyping: Bool
    private var isLink: Bool { address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("novrinremote:") }
    /// Stays while it is tried, so that nothing jumps.
    private var asksForMeeting: Bool { Self.needsMeeting(address: address, code: code) && (navigation.computers.meeting == nil || (navigation.isBusy && !meeting.isEmpty)) }
    static func needsMeeting(address: String, code: String) -> Bool { address.allSatisfy(\.isWhitespace) && PairingCode.normalise(code).map(PairingCode.worksAlone) == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Field(title: "Address or link", example: "192.168.1.10", text: $address, hint: isLink ? nil : "Leave it empty to connect from anywhere.").focused($isTyping)
            if !isLink { Field(title: "Code", example: "ABCDE-FGHJK", text: $code) }
            if asksForMeeting { MeetingField(text: $meeting); Note("The same one as on the other computer. This Mac keeps it once they are paired.") }
            if isLink, let l = PairLink(address) { Note("This link is for the computer at \(l.address.label).") }
            Trouble(text: navigation.problem)
            HStack(spacing: 10) {
                if let cancel { Button("Cancel", action: cancel).keyboardShortcut(.cancelAction) }
                Button("Pair", action: pair).keyboardShortcut(.defaultAction).disabled(!isLink && code.isEmpty)
                if navigation.isBusy { ProgressView().controlSize(.small); Text("Asking the computer").font(.system(size: 13)) }
            }
            .buttonStyle(.chip).disabled(navigation.isBusy)
        }
        .frame(maxWidth: 380, alignment: .leading)
        .onAppear { address = prefilled; isTyping = true }
    }
    private func pair() {
        Task {
            if !isLink { await navigation.pair(address: address, code: code, meeting: asksForMeeting ? meeting.trimmingCharacters(in: .whitespaces) : "") } else if let l = PairLink(address.trimmingCharacters(in: .whitespaces)) { await navigation.pair(l) } else { navigation.ask(.badLink) }
        }
    }
}

/// What must be answered before the window goes on.
struct QuestionView: View {
    let question: Navigation.Question
    let navigation: Navigation
    @State private var text = ""
    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(26).frame(width: 440, alignment: .leading)
                .background(LinearGradient(colors: [Palette.pink.deep, Palette.pink.dark], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Tone.edge))
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .onExitCommand { navigation.close() }
        .onAppear { switch question { case .rename(_, let n): text = n; case .move(_, _, let a): text = a; default: break } }
    }

    @ViewBuilder private var content: some View {
        switch question {
        case .pair(let link):
            head("Pair with the computer at \(link.address.label)?", "A link asked for this. Go on only if you made the link on your own computer just now.")
            buttons("Pair") { await navigation.pair(link) }
        case .badLink:
            head("This pairing link is not complete", "Copy the whole link from the other computer, or type its address and the code.")
            Button("Close") { navigation.close() }.buttonStyle(.chip).keyboardShortcut(.defaultAction)
        case .pairAnother(let address, let again):
            head(again ? "Pair again" : "Add a computer", "On the other computer, open Novrin Remote, choose This Computer, turn it on and press Show a Code.")
            PairForm(navigation: navigation, prefilled: address) { navigation.close() }
        case .rename(let id, let name):
            head("Rename \(name)", "Only this Mac uses the name.")
            Field(title: "Name", example: name, text: $text)
            buttons("Rename", isMain: true) { await navigation.rename(id, to: text) }
        case .move(let id, let name, _):
            head("Change the address of \(name)", "It stays paired: only the same computer is accepted at the new address.")
            Field(title: "Address", example: "192.168.1.10", text: $text)
            buttons("Change", isMain: true) { await navigation.move(id, to: text) }
        case .forget(let id, let name):
            head("Forget \(name)?", "Its key is removed from this Mac. To see it again, you pair again. On \(name) itself, this Mac stays in the list until you remove it there.")
            buttons("Forget") { await navigation.forget(id) }
        case .remember(let id, let name, let waker, let its):
            head("Let \(its) wake \(name)?", "\(its) keeps the name and the hardware address of \(name), and sends the wake signal when one of your paired devices asks.")
            buttons("Allow") { await navigation.remember(id, on: waker) }
        case .removeDevice(let d):
            head("Remove \(d.name)?", "It can no longer see this Mac until it is paired again. If it is connected now, the connection ends.")
            buttons("Remove") { await navigation.remove(d) }
        case .removeTarget(let t):
            head("Stop waking \(t.name)?", "This Mac no longer sends the wake signal to \(t.name) for your devices.")
            buttons("Remove") { await navigation.remove(t) }
        case .lock(let name):
            head("Lock \(name)?", "This version cannot unlock it. Somebody has to type the password there.")
            buttons("Lock") { navigation.act(.lock) }
        case .sleep(let name):
            head("Put \(name) to sleep?", "The connection ends. Wake it from the list; that does not work with every computer.")
            buttons("Sleep") { navigation.act(.sleep) }
        }
    }
    @ViewBuilder private func head(_ title: String, _ text: String) -> some View {
        Text(title).font(.system(size: 19, weight: .medium)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        Note(text)
    }
    @ViewBuilder private func buttons(_ yes: String, isMain: Bool = false, _ action: @escaping () async -> Void) -> some View {
        Trouble(text: navigation.problem)
        HStack(spacing: 10) {
            Button("Cancel") { navigation.close() }.keyboardShortcut(.cancelAction)
            Button(yes) { Task { await action() } }.keyboardShortcut(isMain ? .defaultAction : nil)
            if navigation.isBusy { ProgressView().controlSize(.small) }
        }
        .buttonStyle(.chip).disabled(navigation.isBusy)
        if let m = navigation.message { Note(m) }
    }
}
