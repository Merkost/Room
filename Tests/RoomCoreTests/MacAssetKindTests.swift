import Testing
@testable import RoomCore

struct MacAssetKindTests {
    @Test func assetFoldersAreNamedByWhatTheyAreFor() {
        #expect(MacAssetKind.of(folder: "com_apple_MobileAsset_UAF_FM_GenerativeModels") == .intelligence)
        #expect(MacAssetKind.of(folder: "com_apple_MobileAsset_UAF_Siri_Understanding") == .intelligence)
        #expect(MacAssetKind.of(folder: "com_apple_MobileAsset_iOSSimulatorRuntime") == .simulators)
        #expect(MacAssetKind.of(folder: "com_apple_MobileAsset_Font8") == .other)
        #expect(MacAssetKind.of(folder: "PreinstalledAssetsV2") == .other)
    }

    @Test func aLockedModelFolderMakesItsPlaceALowerBound() {
        let places = MacAssetKind.places([
            ("com_apple_MobileAsset_UAF_Siri_Understanding", 2_000, true),
            ("com_apple_MobileAsset_UAF_FM_GenerativeModels", 0, false),
            ("com_apple_MobileAsset_iOSSimulatorRuntime", 8_000, true),
            ("com_apple_MobileAsset_Font8", 0, true),
        ])
        #expect(places.map(\.id) == ["intelligence", "simulators"], "nothing measured, nothing shown")
        let models = places[0]
        #expect(models.bytes == 2_000 && models.atLeast)
        #expect(models.note.contains("doesn’t let apps measure"))
        #expect(!places[1].atLeast)
    }
}
