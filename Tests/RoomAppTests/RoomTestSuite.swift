import Foundation

/// The settings suite a test passes to `UserDefaults`, kept in the temporary folder.
///
/// A suite named plainly stays behind in `~/Library/Preferences` as an empty file
/// even after it is cleared. One named by a path is written there instead, where
/// macOS clears it out.
func roomTestSuite(_ name: String) -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RoomTestSettings", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appendingPathComponent(name).path
}
