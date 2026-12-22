import RemoteCore
import NovrinUI
import SwiftUI

enum Level {
    case ok, warning, quiet, asking
    var symbol: String { switch self { case .ok: "checkmark.circle.fill"; case .warning: "exclamationmark.triangle.fill"; case .quiet: "moon.fill"; case .asking: "clock" } }
    var colour: Color { switch self { case .ok: Palette.pink.bright; case .warning: Tone.warning; case .quiet, .asking: Tone.secondary } }
}

/// A symbol and a word, never a colour alone.
struct StateWord: View {
    let level: Level
    let word: String
    var symbol: String?
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol ?? level.symbol).foregroundStyle(level.colour).accessibilityHidden(true)
            Text(word)
        }
        .font(.system(size: 13, weight: .semibold)).fixedSize()
    }
}

/// The kit's glass card on a darker ground, so that small text stays readable on the light part of the backdrop.
struct Pane<Content: View>: View {
    var title: String?
    var emblem: Emblem?
    @ViewBuilder let content: Content
    var body: some View { Card(title, emblem: emblem) { content }.background(Palette.pink.dark.opacity(0.5), in: .rect(cornerRadius: 18, style: .continuous)) }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.78)).fixedSize(horizontal: false, vertical: true) }
}

/// A text with a symbol above the page, and what can be done about it.
struct Banner<Buttons: View>: View {
    let symbol: String
    let title: String
    var text: String?
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Tone.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                if let text { Note(text) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            buttons.buttonStyle(.chip)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Palette.pink.dark.opacity(0.65), in: .rect(cornerRadius: 12)).padding(.horizontal, 28)
    }
}

/// A page's heading and its cards.
struct Scroll<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                PageHead(title, note: note).padding(.bottom, 6)
                content
            }
            .frame(maxWidth: 900).padding(.horizontal, 28).padding(.bottom, 32).frame(maxWidth: .infinity)
        }
    }
}
