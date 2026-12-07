#if !ROOM_APP_STORE
import AppKit
import RoomCore
import SwiftUI

struct RoomUnusedAppsSheet: View {
    let model: RoomUnusedAppsModel
    var waitingForCleanUp = false
    var openedWithKeyboard = false
    let close: () -> Void

    private enum Focus: Hashable { case row(String), finder(String), done }
    @FocusState private var focus: Focus?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private typealias Layout = RoomTokens.UnusedApps

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: RoomUnusedAppsModel.title,
                             subtitle: "macOS can miss apps started by other apps.")
            switch waitingForCleanUp ? .looking : model.phase {
            case .looking:
                HStack(spacing: RoomTokens.Space.inner) {
                    if !waitingForCleanUp { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text(waitingForCleanUp ? "Room will look after Clean Up finishes." : "Looking for apps…")
                }
                .font(RoomTokens.Typography.body)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .frame(minHeight: Layout.rowHeight, alignment: .leading)
            case .empty:
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    Text("No apps found").font(RoomTokens.Typography.bodyStrong)
                    Text("Room looks for apps of 100 MB or more that haven’t been opened in six months.")
                        .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                }
                .frame(minHeight: Layout.rowHeight, alignment: .leading)
            case .results:
                if let bytes = model.totalAllocatedBytes {
                    HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
                        RoomMaskable(RoomFormat.gb(bytes)).font(Layout.figure)
                        Text("in these apps").font(RoomTokens.Typography.body)
                            .foregroundStyle(RoomTokens.Ink.secondary)
                    }
                }
                appList
            }
            footer
        }
        .foregroundStyle(RoomTokens.Ink.graphite)
        .padding(.horizontal, RoomTokens.Screen2.sheetPad)
        .padding(.top, RoomTokens.Screen2.sheetPad)
        .padding(.bottom, RoomTokens.Screen2.sheetPadBottom)
        .frame(width: Layout.width)
        .background(reduceTransparency ? RoomTokens.Surface.canvas : RoomTokens.Surface.sheetGlass,
                    in: .rect(cornerRadius: RoomTokens.Screen2.sheetRadius))
        .focusSection()
        .onExitCommand(perform: close)
        .task {
            if openedWithKeyboard { focus = .done }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("RoomUnusedAppsSheet")
    }

    private var appList: some View {
        let height = min(CGFloat(model.apps.count) * Layout.rowHeight, Layout.listHeight)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.apps) { app in
                    appRow(RoomUnusedAppRow(app: app))
                        .overlay(alignment: .bottom) {
                            if app.id != model.apps.last?.id {
                                rule.padding(.leading, Layout.icon + RoomTokens.Space.inner + RoomTokens.Space.tight)
                            }
                        }
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: height)
        .overlay(alignment: .top) { rule }
        .overlay(alignment: .bottom) { rule }
    }

    private var rule: some View {
        Rectangle().fill(RoomTokens.Surface.line).frame(height: Layout.rule).accessibilityHidden(true)
    }

    private func appRow(_ row: RoomUnusedAppRow) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            HStack(spacing: RoomTokens.Space.inner) {
                appIcon(row)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight / 2) {
                    RoomMaskable(row.app.name, kind: .name)
                        .font(RoomTokens.Screen2.listName).lineLimit(1).truncationMode(.middle)
                    Group {
                        if hide.masksNow { Text("Date hidden") } else { Text(verbatim: row.opened) }
                    }
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: RoomTokens.Space.inner)
                RoomMaskable(row.size)
                    .font(RoomTokens.Typography.captionNumeric)
                    .foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
            }
            .padding(.horizontal, RoomTokens.Space.tight)
            .frame(height: Layout.rowHeight)
            .contentShape(Rectangle())
            .focusable()
            .focused($focus, equals: .row(row.app.id))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel(hide: hide))
            showInFinder(row)
                .padding(.trailing, RoomTokens.Space.tight)
        }
    }

    private func appIcon(_ row: RoomUnusedAppRow) -> some View {
        Group {
            if let data = row.iconData(hide: hide), let icon = NSImage(data: data) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "macwindow").font(RoomTokens.Typography.lead)
                    .foregroundStyle(RoomTokens.Ink.tertiary)
            }
        }
        .frame(width: Layout.icon, height: Layout.icon)
        .accessibilityHidden(true)
    }

    private func showInFinder(_ row: RoomUnusedAppRow) -> some View {
        let enabled = row.canReveal(hide: hide)
        return Button { model.showInFinder(row.app, hide: hide) } label: {
            HStack(spacing: RoomTokens.Space.tight) {
                Text("Show in Finder")
                Image(systemName: "arrow.up.right").accessibilityHidden(true)
            }
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(enabled ? accent.text : RoomTokens.Ink.tertiary)
            .fixedSize()
        }
        .roomLink(accent)
        .disabled(!enabled)
        .focused($focus, equals: .finder(row.app.id))
        .accessibilityLabel(row.revealLabel(hide: hide))
    }

    private var footer: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            Text("Room leaves apps in place. To remove one, drag it to Trash in Finder.")
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Done", action: close).roomQuiet().keyboardShortcut(.cancelAction)
                .focused($focus, equals: .done)
        }
    }
}

struct RoomUnusedAppsEntry {
    let model: RoomUnusedAppsModel
    let open: () -> Void
}

extension EnvironmentValues {
    @Entry var roomUnusedAppsEntry: RoomUnusedAppsEntry?
}

struct RoomUnusedAppsLink: View {
    @Environment(\.roomUnusedAppsEntry) private var entry
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent

    var body: some View {
        if let entry, let summary = entry.model.summary(hide: hide) {
            Button(action: entry.open) {
                HStack(spacing: RoomTokens.Space.tight) {
                    Text(verbatim: summary)
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.caption)
            }
            .roomLink(accent)
            .accessibilityLabel(summary)
            .accessibilityIdentifier("RoomCleanUpUnusedApps")
        }
    }
}
#endif
