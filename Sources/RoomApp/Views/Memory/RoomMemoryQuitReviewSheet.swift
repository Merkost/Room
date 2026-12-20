#if !ROOM_APP_STORE
import RoomCore
import SwiftUI

struct MemoryQuitReviewSheet: View {
    let review: MemoryQuitReview
    let isApplying: Bool
    let cancel: () -> Void
    let request: () -> Void
    @Environment(\.roomAccent) private var accent

    var body: some View {
        let apps = review.count == 1 ? "1 item" : "\(review.count) items"
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Quit \(apps)?", subtitle: review.background.isEmpty
                ? "Each may ask you to save first. Nothing is forced to close."
                : "Each is asked to stop, and unsaved work may be lost. Nothing is forced to close.")
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(review.applications) { application in
                        HStack(spacing: RoomTokens.Space.row) {
                            RoomProcessIcon(pid: application.id, name: application.name)
                            RoomMaskable(application.name, kind: .name)
                            Spacer()
                            RoomMaskable(application.residentBytes.map(RoomFormat.memory) ?? "Not measured")
                                .monospacedDigit().foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        .frame(minHeight: RoomTokens.Screen2.listRow)
                        .accessibilityElement(children: .combine)
                    }
                    ForEach(review.background) { process in
                        HStack(spacing: RoomTokens.Space.row) {
                            RoomProcessIcon(pid: process.id, name: process.name)
                            RoomMaskable(process.name, kind: .name)
                            Spacer()
                            RoomMaskable(process.residentBytes.map(RoomFormat.memory) ?? "Not measured")
                                .monospacedDigit().foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        .frame(minHeight: RoomTokens.Screen2.listRow)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: RoomTokens.Space.row) {
                if isApplying { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: cancel).roomSecondary().keyboardShortcut(.cancelAction).disabled(isApplying)
                Button("Quit \(apps)", action: request).roomPrimary(accent).keyboardShortcut(.defaultAction).disabled(isApplying)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: RoomTokens.Screen2.sheetWidth)
    }
}
#endif
