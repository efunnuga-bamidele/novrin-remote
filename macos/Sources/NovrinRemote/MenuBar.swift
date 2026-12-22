import AppKit
import RemoteCore
import NovrinUI
import SwiftUI

/// The symbol in the menu bar, and the small panel below it.
@MainActor final class MenuBar: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: HostModel
    private let content: () -> PanelView

    init(_ model: HostModel, content: @escaping () -> PanelView) {
        (self.model, self.content) = (model, content)
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        update()
    }

    /// What VoiceOver says for the symbol; it is also the help text.
    var words: String { item.button?.accessibilityLabel() ?? "" }

    private func update() {
        withObservationTracking {
            let words = "Novrin Remote. \(model.sentence)", viewer = model.status.viewer
            let image = NSImage(systemSymbolName: viewer != nil ? "eye.fill" : "display", accessibilityDescription: words)
            // Another colour and the name: this has to be noticed
            item.button?.image = viewer == nil ? image : image?.withSymbolConfiguration(.init(paletteColors: [.systemPink]))
            item.button?.imagePosition = .imageLeading
            item.button?.title = viewer.map { " " + $0.name.prefix(20) } ?? ""
            item.button?.setAccessibilityLabel(words)
            item.button?.toolTip = words
        } onChange: { [weak self] in Task { @MainActor in self?.update() } }
    }

    @objc private func toggle() {
        if popover.isShown { return close() }
        guard let button = item.button else { return }
        let host = NSHostingController(rootView: content())
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        host.view.window?.makeKey()
    }
    func close() { popover.performClose(nil) }
    func popoverDidClose(_ notification: Notification) { popover.contentViewController = nil }
}

extension HostModel {
    var sentence: String {
        if let v = status.viewer { "\(v.name) sees this screen" } else if !status.isOn { "Nobody can see this Mac" } else if let p = status.problem { p.text } else { "Your paired devices can see this Mac" }
    }
}

/// Whether this Mac can be seen, and by whom, at a glance.
struct PanelView: View {
    let host: HostModel
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: host.status.viewer != nil ? "eye.fill" : "display").font(.system(size: 15)).foregroundStyle(Palette.pink.bright).accessibilityHidden(true)
                Text(host.sentence).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            if let v = host.status.viewer {
                HStack {
                    Note("Since \(v.since.formatted(date: .omitted, time: .shortened))")
                    Spacer()
                    Button("Disconnect") { Task { await host.disconnect() } }.buttonStyle(.chip).background(DisconnectPlace())
                }
            }
            if let n = host.notice { Note(n) }
            if let p = host.problem { Trouble(text: p) }
            Toggle("Let my devices see this Mac", isOn: Binding { host.status.isOn } set: { host.turn(on: $0) }).toggleStyle(.switch).font(.system(size: 13))
            Divider()
            HStack {
                Button("Open Novrin Remote", action: open).keyboardShortcut(.defaultAction)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q").accessibilityLabel("Quit Novrin Remote")
            }
            .buttonStyle(.chip)
        }
        .padding(18).frame(width: 340, alignment: .leading)
        // Larger than the panel, so that its arrow has the same colour
        .background { LinearGradient(colors: [Palette.pink.deep, Palette.pink.dark], startPoint: .top, endPoint: .bottom).padding(-30) }
        .foregroundStyle(.white).environment(\.palette, .pink).environment(\.colorScheme, .dark)
    }
}
