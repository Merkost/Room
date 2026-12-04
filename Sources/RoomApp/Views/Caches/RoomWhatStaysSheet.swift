import SwiftUI

struct RoomWhatStaysSheet: View {
    let model: RoomViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @State private var stagedRemovals: Set<UUID> = []
    private let removalPrefix = "caches:ignore:"

    private var rules: [RoomIgnoreRule] {
        (model.ignoreStore?.rules ?? []).filter { !stagedRemovals.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Never suggest", subtitle: rules.isEmpty
                ? "Add a folder and Clean Up leaves it out." : "Clean Up leaves these places out.")
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    ForEach(rules) { rule in
                        HStack(spacing: RoomTokens.Space.row) {
                            RoomThingIcon(path: rule.path, fallback: .folder, size: RoomTokens.Screen2.iconSmall)
                            VStack(alignment: .leading, spacing: 1) {
                                RoomMaskable((rule.path as NSString).lastPathComponent, kind: .name).lineLimit(1)
                                RoomMaskable((rule.path as NSString).abbreviatingWithTildeInPath, kind: .name)
                                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: RoomTokens.Space.row)
                            RoomInlineConfirmButton(id: removalPrefix + rule.id.uuidString,
                                title: String(localized: "caches.ignore.remove", defaultValue: "Remove…", table: "Caches", bundle: RoomCopy.bundle),
                                confirmTitle: String(localized: "caches.ignore.confirm", defaultValue: "Remove rule?", table: "Caches", bundle: RoomCopy.bundle),
                                doneLine: String(localized: "caches.ignore.removed", defaultValue: "Rule removed.", table: "Caches", bundle: RoomCopy.bundle),
                                isAllowed: !model.isWorking && !model.isScanning,
                                stage: { stagedRemovals.insert(rule.id) },
                                commit: { Task { await model.removeIgnoreRules([rule.id]); stagedRemovals.remove(rule.id) } },
                                undo: { stagedRemovals.remove(rule.id) })
                        }
                    }
                    RoomInlineUndoRows(prefix: removalPrefix)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 390)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add folder…") { Task { await model.chooseIgnoreLocation() } }
                    .roomLink(accent).disabled(model.isWorking || model.isScanning)
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
        .task { await model.ignoreStore?.load() }
        .onDisappear { RoomInlineConfirmCenter.shared.finishAll(prefix: removalPrefix) }
    }
}
