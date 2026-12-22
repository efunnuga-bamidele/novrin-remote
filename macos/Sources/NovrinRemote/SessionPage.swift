import NovrinUI
import RemoteCore
import SwiftUI

/// The picture of another computer, and what can be done with it.
struct SessionPage: View {
    @Bindable var model: SessionModel
    let navigation: Navigation
    private var session: ViewerSession { model.session }
    private var isOpen: Bool { session.state == .open }

    var body: some View {
        ZStack {
            Backdrop(.pink)
            VStack(spacing: 0) {
                Text(model.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).padding(.horizontal, 90).frame(height: 30).accessibilityAddTraits(.isHeader)
                bar.padding(.horizontal, 12).padding(.bottom, 8)
                ZStack {
                    Color.black.opacity(0.45)
                    PictureArea(model: model, isFitted: model.isFitted, isGrey: !isOpen, isLive: model.isLive)
                    card
                }
                .overlay { Rectangle().strokeBorder(model.isLive ? Palette.pink.bright : .clear, lineWidth: 2).allowsHitTesting(false) }
                below.padding(.horizontal, 14).frame(height: 38)
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(.white).tint(Palette.pink.bright).environment(\.palette, .pink).environment(\.colorScheme, .dark)
        .onAppear { model.start() }
        .onChange(of: session.state) { old, _ in model.changed(from: old) }
        .onChange(of: model.mayAct) { _, may in if !may { model.leave() } }
        .onChange(of: navigation.question) { _, q in if q != nil { model.leave() } }
    }

    // MARK: above

    private var bar: some View {
        HStack(spacing: 10) {
            Picker("Size of the picture", selection: $model.isFitted) { Text("Fitted").tag(true); Text("Real Size").tag(false) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            if session.screens.count > 1 {
                Picker("Screen", selection: Binding { session.screen?.id ?? "" } set: { model.choose($0) }) { ForEach(session.screens) { Text($0.name).tag($0.id) } }.labelsHidden().frame(maxWidth: 160)
            }
            Toggle("View only", isOn: $model.viewOnly).toggleStyle(.checkbox).fixedSize()
            Spacer(minLength: 4)
            Menu("Keys") {
                keys(SpecialKey.usual(model.system))
                Divider()
                keys(SpecialKey.single)
                Menu("Arrows and Pages") { keys(SpecialKey.arrows) }
                Menu("F Keys") { keys(SpecialKey.functions) }
            }
            .fixedSize().disabled(!model.mayAct)
            Menu("Clipboard") {
                if session.rights.contains(.clipboard) {
                    Button("Send the Text to \(model.name)") { model.clipboard(send: true) }.disabled(model.viewOnly)
                    Button("Get the Text from \(model.name)") { model.clipboard(send: false) }
                } else { Text("Allow it at \(model.name) first, under This Computer") }
            }
            .fixedSize().disabled(!isOpen)
            Group {
                Button("Lock…") { navigation.ask(.lock(name: model.name)) }.accessibilityLabel("Lock \(model.name)")
                Button("Sleep…") { navigation.ask(.sleep(name: model.name)) }.accessibilityLabel("Put \(model.name) to sleep")
            }
            .disabled(!model.mayAct)
            Button { Task { await navigation.closeSession() } } label: { Label("Disconnect", systemImage: "xmark") }.accessibilityLabel("Disconnect from \(model.name)")
        }
        .buttonStyle(.chip).font(.system(size: 13))
    }
    private func keys(_ all: [SpecialKey]) -> some View { ForEach(all) { k in Button(k.title) { model.press(k) } } }

    // MARK: below

    private var below: some View {
        HStack(spacing: 10) {
            if let n = session.notice {
                Image(systemName: "info.circle.fill").foregroundStyle(Palette.pink.bright).accessibilityHidden(true)
                Text(n).lineLimit(2)
                Spacer(minLength: 8)
                Button("Dismiss") { session.notice = nil }.buttonStyle(.chip)
            } else {
                Image(systemName: symbol.0).foregroundStyle(symbol.1).accessibilityHidden(true)
                Text(model.words).lineLimit(2)
                Spacer(minLength: 8)
                if model.isLive { Text("⌃⌥⌘ leaves").fontWeight(.semibold).accessibilityHidden(true) }
            }
        }
        .font(.system(size: 13))
    }
    private var symbol: (String, Color) {
        switch session.state {
        case .connecting: ("clock", Tone.secondary)
        case .again: ("arrow.clockwise", Tone.warning)
        case .busy, .ended: ("xmark.circle", Tone.secondary)
        case .open: session.hint != nil ? ("exclamationmark.triangle.fill", Tone.warning) : model.isLive ? ("cursorarrow.rays", Palette.pink.bright) : ("eye.fill", Palette.pink.bright)
        }
    }

    // MARK: instead of the picture

    @ViewBuilder private var card: some View {
        switch session.state {
        case .connecting: panel("Connecting to \(model.name)") { ProgressView().controlSize(.small) }
        case .again: panel("Connecting again…", "The line to \(model.name) broke. This goes on for up to a minute.") { ProgressView().controlSize(.small) }
        case .busy:
            panel("\(model.name) is in use", "Another of your devices is connected to it. Taking over ends that connection.") {
                Button("Take Over") { session.connect(takeOver: true) }
                Button("Back") { Task { await navigation.closeSession() } }
            }
        case .ended(let why):
            let p = navigation.computers.problems[model.id]
            panel("Not connected", why) {
                if p == .tokenRefused { Button("Pair Again…") { Task { await navigation.pairInstead(model.id) } } } else if p == nil {
                    Button("Connect Again") { session.connect() }
                    if model.mayWake { Button("Wake") { Task { await navigation.wakeInstead(model.id) } }.accessibilityLabel("Wake \(model.name)") }
                }
                Button("Back") { Task { await navigation.closeSession() } }
            }
        case .open: if !model.hasPicture, session.hint != nil { panel("No picture", session.hint) { EmptyView() } }
        }
    }
    private func panel(_ title: String, _ text: String? = nil, @ViewBuilder _ buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 19, weight: .medium)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let text { Note(text) }
            HStack(spacing: 10) { buttons() }.buttonStyle(.chip)
        }
        .padding(24).frame(width: 420, alignment: .leading)
        .background(LinearGradient(colors: [Palette.pink.deep, Palette.pink.dark], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Tone.edge))
    }
}
