import SwiftUI

extension RoomTokens {
    enum SharePicture {
        static let size = CGSize(width: 760, height: 600)
        static let scale: CGFloat = 2
        static let margin: CGFloat = 48
        static let planHeight: CGFloat = 278
        static let roomGap: CGFloat = 4
        static let roomRadius: CGFloat = 12
        static let dotInset: CGFloat = 12
        static let roomWash = 0.36
        static let heroTracking: CGFloat = -2.6
        static let hero = Font.custom(RoomDS.displayFamilyName, fixedSize: 78).weight(.medium)
        static let suffix = Font.custom(RoomDS.displayFamilyName, fixedSize: 34).weight(.medium)
        static let brand = Font.system(size: 16, weight: .semibold)
        static let legend = Font.system(size: 13, weight: .medium)
        static let markSize: CGFloat = 29
        static let legendMark: CGFloat = 8
        static let legendColumn: CGFloat = 118
        static let sheetWidth: CGFloat = 608
        static let paper = RoomDS.Brand.paper
        static let ink = RoomDS.Brand.ink
        static let quietInk = RoomDS.Brand.ink2
        static let rule = RoomDS.Product.line2
        static let free = RoomDS.Accent.text
        static let unscanned = RoomDS.Product.hatch
    }
}
