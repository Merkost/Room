import Foundation
import Testing
@testable import RoomCore

struct ProtectedPlacesTests {
    @Test func answersLikeComparingEachPair() {
        let paths = ["/", "/Movies", "/Movies/Clips", "/Movies/Clips/One.mov", "/Movies/Clips/one.MOV", "/Movies/Clips 2",
                     "/Movies/Caf\u{E9}/a", "/Movies/CAFE\u{301}", "/Movies/\u{301}odd/a", "/Movies/\u{301}odd", "/Music", "/tmp/a",
                     "/private/tmp"].map(RoomProtectionPath.init)
        for place in paths {
            for path in paths {
                #expect(ProtectedPlaces([place]).overlaps(path) == place.overlaps(path), "\(place) and \(path)")
            }
        }
    }

    @Test func manyPlacesAreAskedAtOnce() {
        let places = ProtectedPlaces(["/Movies/Clips/One.mov", "/Music/Live/"].map(RoomProtectionPath.init))
        func overlaps(_ path: String) -> Bool { places.overlaps(RoomProtectionPath(path)) }
        #expect(overlaps("/Movies") && overlaps("/movies/clips") && overlaps("/Movies/Clips/ONE.mov"))
        #expect(overlaps("/Music") && overlaps("/Music/Live") && overlaps("/Music/Live/Set 1/a.wav"))
        #expect(!overlaps("/Movies/Clips/Two.mov") && !overlaps("/Movies/Cli") && !overlaps("/Music/Live 2"))
        #expect(!ProtectedPlaces([]).overlaps(RoomProtectionPath("/")))
    }
}
