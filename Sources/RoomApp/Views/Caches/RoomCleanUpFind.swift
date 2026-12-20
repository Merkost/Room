import SwiftUI

/// Takes the place of the view switch while Find is open. The saved view is untouched.
struct RoomCleanUpFindField: View {
    @Bindable var find: RoomCleanUpFindState
    let covered: Bool
    @FocusState private var focused: Bool
    @Environment(\.roomAccent) private var accent

    private var title: String { find.inGroup ? "Find in this group" : "Find in Clean Up" }

    var body: some View {
        HStack(spacing: RoomTokens.Space.row) {
            HStack(spacing: RoomTokens.Space.tight) {
                Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut(covered ? nil : KeyboardShortcut("f", modifiers: .command))
                    .accessibilityLabel("Focus search")
                TextField(title, text: $find.text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onExitCommand { if !covered { find.close() } }
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("RoomCleanUpFindField")
                if !find.text.isEmpty {
                    Button { find.text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("RoomCleanUpClear")
                }
            }
            .buttonStyle(.plain)
            .font(RoomTokens.Typography.body)
            .padding(.horizontal, RoomTokens.Space.row)
            .frame(width: RoomTokens.CleanUp.switchWidth, height: RoomTokens.Control.height)
            .background(RoomTokens.Surface.group, in: Capsule())
            .overlay { Capsule().strokeBorder(focused ? accent.text : RoomTokens.Surface.line) }
            Button("Done", action: find.close)
                .roomLink(accent)
                .keyboardShortcut(covered ? nil : .cancelAction)
                .accessibilityLabel("Close Find")
                .accessibilityIdentifier("RoomCleanUpFindDone")
        }
        // Review and Go to own Escape until dismissed. Restore the same
        // field when the person comes back, keeping their query in place.
        .disabled(covered)
        .onChange(of: covered, initial: true) { _, covered in focused = !covered }
    }
}

/// Keep the feedback in view as results scroll. A new query or a changed scan
/// immediately retires the old buttons, even before the new search completes.
struct RoomCleanUpFindList<Rows: View>: View {
    let find: RoomCleanUpFindState
    let scope: RoomCleanUpSearch
    let model: RoomViewModel
    let items: [RoomCleanUpItem]
    @ViewBuilder var rows: (RoomCleanUpSearch.Results?) -> Rows

    private struct Request: Equatable {
        let text: String
        let scope: RoomCleanUpSearch
    }

    @State private var index = RoomCleanUpSearch.Index()
    @State private var reply: (request: Request, matches: RoomCleanUpSearch.Results)?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        let request = Request(text: hide.isOn ? "" : find.text.trimmingCharacters(in: .whitespacesAndNewlines),
                              scope: find.scope(in: scope))
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if request.text.isEmpty {
                if let group = find.initialRows(in: request.scope) {
                    feedback(group)
                    if group.count > 0 { results(group) }
                } else {
                    results(nil)
                }
            } else if let reply, reply.request == request {
                feedback(reply.matches)
                if reply.matches.count > 0 { results(reply.matches) }
            } else {
                Text("Searching…")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: request) {
            guard !request.text.isEmpty else {
                reply = nil
                if !hide.isOn { await index.prepare(request.scope) }
                return
            }
            guard let matches = await request.scope.find(request.text, using: index), !Task.isCancelled else { return }
            reply = (request, matches)
        }
    }

    private func feedback(_ matches: RoomCleanUpSearch.Results) -> some View {
        let outside = matches.chosenOutside(items) { model.isEntrySelected($0, sourceID: $1) }
        let empty = find.inGroup ? "No matches in this group" : "No matches in this scan"
        return HStack(spacing: RoomTokens.Space.row) {
            Text(matches.count == 0 ? empty : matches.count == 1 ? "1 result" : "\(matches.count.formatted()) results")
                .foregroundStyle(RoomTokens.Ink.secondary)
                .accessibilityIdentifier("RoomCleanUpResultCount")
            Spacer(minLength: 0)
            if find.inGroup && matches.count == 0 && !find.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Search all places", action: find.searchAll)
                    .roomLink(accent)
                    .accessibilityHint("Keeps your search and looks across this scan")
                    .accessibilityIdentifier("RoomCleanUpSearchAll")
            } else if outside > 0 {
                Button("\(RoomFormat.gb(outside)) chosen outside results", action: find.showAll)
                    .roomLink(accent)
                    .help("Show everything in this scan")
                    .accessibilityHint("Clears the search without changing your selection")
                    .accessibilityIdentifier("RoomCleanUpOutside")
            } else if find.inGroup {
                Button("Show all places", action: find.showAll).roomLink(accent)
            } else if matches.count == 0 {
                Button("Clear search", action: find.showAll).roomLink(accent)
            }
        }
        .font(RoomTokens.Typography.caption)
    }

    private func results(_ matches: RoomCleanUpSearch.Results?) -> some View {
        ScrollView {
            rows(matches)
                .padding(.horizontal, RoomTokens.Space.row)
                .padding(.bottom, RoomTokens.Space.group)
        }
        .padding(.horizontal, -RoomTokens.Space.row)
        .roomScrollFade()
    }
}
