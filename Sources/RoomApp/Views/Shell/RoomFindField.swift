import SwiftUI

struct RoomFindButton: View {
    let title: String
    let identifier: String
    let covered: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "magnifyingglass")
                .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(covered ? nil : KeyboardShortcut("f", modifiers: .command))
        .disabled(covered)
        .help("\(title) (⌘F)")
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

struct RoomFindField: View {
    let title: String
    let prefix: String
    @Binding var text: String
    let covered: Bool
    let close: () -> Void
    var move: ((Int) -> Bool)?
    var submit: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.roomAccent) private var accent

    var body: some View {
        HStack(spacing: RoomTokens.Space.row) {
            HStack(spacing: RoomTokens.Space.tight) {
                Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut(covered ? nil : KeyboardShortcut("f", modifiers: .command))
                    .accessibilityLabel("Focus search")
                TextField(title, text: $text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onExitCommand { if !covered { close() } }
                    .onSubmit { if !covered { submit?() } }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                        guard !covered, let move,
                              key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                        return move(key.key == .upArrow ? -1 : 1) ? .handled : .ignored
                    }
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(prefix + "FindField")
                if !text.isEmpty {
                    Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier(prefix + "Clear")
                }
            }
            .buttonStyle(.plain)
            .font(RoomTokens.Typography.body)
            .padding(.horizontal, RoomTokens.Space.row)
            .frame(width: RoomTokens.CleanUp.switchWidth, height: RoomTokens.Control.height)
            .background(RoomTokens.Surface.group, in: Capsule())
            .overlay { Capsule().strokeBorder(focused ? accent.text : RoomTokens.Surface.line) }
            Button("Done", action: close)
                .roomLink(accent)
                .keyboardShortcut(covered ? nil : .cancelAction)
                .accessibilityLabel("Done")
                .accessibilityHint("Closes Find")
                .accessibilityIdentifier(prefix + "FindDone")
        }
        // An overlay owns Escape until dismissal. Return to the same query afterwards.
        .disabled(covered)
        .onChange(of: covered, initial: true) { _, covered in focused = !covered }
    }
}
