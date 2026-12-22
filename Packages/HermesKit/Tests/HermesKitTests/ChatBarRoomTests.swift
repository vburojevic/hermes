import CoreGraphics
import Testing
@testable import HermesKit

/// The bottom bar's share of the height over the keyboard (`docs/composer.md` §1).
struct ChatBarRoomTests {
    @Test(arguments: [
        // Keyboard up: the Duo's outer screen, an iPhone SE, an iPhone 17.
        (92.0, 362.0, ChatBarRoom.Level.tight),
        (64, 407, .tight),
        (106, 520, .tight),
        // A turned phone with the keyboard up.
        (54, 190, .cramped),
        // No keyboard, and an iPad.
        (106, 840, .full),
        (74, 1100, .full),
    ])
    func levels(ceiling: CGFloat, bottom: CGFloat, level: ChatBarRoom.Level) {
        #expect(ChatBarRoom.level(ceiling: ceiling, bottom: bottom, accessibilitySize: false) == level)
    }

    @Test func largeTextIsTightSooner() {
        #expect(ChatBarRoom.level(ceiling: 100, bottom: 660, accessibilitySize: false) == .full)
        #expect(ChatBarRoom.level(ceiling: 100, bottom: 660, accessibilitySize: true) == .tight)
    }

    @Test func theCardsPillGivesWayOnAShortScreenAndToLargeText() {
        // iPhone 17 turned, iPhone Duo's cover, iPhone SE: each with its keyboard up.
        #expect(!ChatBarRoom.fitsCardsPill(top: 54, bottom: 195, accessibilitySize: false))
        #expect(!ChatBarRoom.fitsCardsPill(top: 76, bottom: 369, accessibilitySize: false))
        #expect(ChatBarRoom.fitsCardsPill(top: 64, bottom: 407, accessibilitySize: false))
        #expect(!ChatBarRoom.fitsCardsPill(top: 64, bottom: 407, accessibilitySize: true))
        #expect(ChatBarRoom.fitsCardsPill(top: nil, bottom: 407, accessibilitySize: true))
    }

    @Test func nothingIsTightBeforeItIsMeasured() {
        #expect(ChatBarRoom.level(ceiling: nil, bottom: 300, accessibilitySize: false) == .full)
        #expect(ChatBarRoom.level(ceiling: 100, bottom: nil, accessibilitySize: false) == .full)
        #expect(ChatBarRoom.level(ceiling: 0, bottom: 0, accessibilitySize: false) == .full)
    }

    @Test func aShortBarLeavesTheChatItsLines() {
        #expect(ChatBarRoom.cap(ceiling: 92, bottom: 362, level: .tight) == 180)
        #expect(ChatBarRoom.cap(ceiling: 92, bottom: 369, level: .tight) == 180)
        #expect(ChatBarRoom.cap(ceiling: 54, bottom: 130, level: .cramped) == 0)
        #expect(ChatBarRoom.cap(ceiling: 106, bottom: 840, level: .full) == nil)
        #expect(ChatBarRoom.cap(ceiling: nil, bottom: 840, level: .tight) == nil)
    }

    @Test func thePartsShowWholeWhereThereIsRoom() {
        #expect(ChatBarRoom.partsHeight(ideal: 160, composer: 120, offered: 700, cap: nil, spacing: 10) == 160)
        #expect(ChatBarRoom.partsHeight(ideal: 160, composer: 120, offered: nil, cap: nil, spacing: 10) == 160)
        #expect(ChatBarRoom.partsHeight(ideal: 160, composer: 120, offered: 330, cap: 300, spacing: 10) == 160)
    }

    @Test func thePartsGiveWayToTheChatDownToARow() {
        #expect(ChatBarRoom.partsHeight(ideal: 160, composer: 120, offered: 330, cap: 240, spacing: 10) == 110)
        #expect(ChatBarRoom.partsHeight(ideal: 160, composer: 120, offered: 270, cap: 180, spacing: 10) == ChatBarRoom.row)
        #expect(ChatBarRoom.partsHeight(ideal: 44, composer: 120, offered: 270, cap: 180, spacing: 10) == 44)
    }

    @Test func theComposerLeavesTheChatAndARowTheirRoom() {
        #expect(ChatBarRoom.composerOffer(300, parts: nil, cap: nil, spacing: 10) == 300)
        #expect(ChatBarRoom.composerOffer(300, parts: nil, cap: 220, spacing: 10) == 220)
        #expect(ChatBarRoom.composerOffer(300, parts: 160, cap: 220, spacing: 10) == 220 - ChatBarRoom.row - 10)
        #expect(ChatBarRoom.composerOffer(300, parts: 44, cap: 220, spacing: 10) == 166)
        #expect(ChatBarRoom.composerOffer(50, parts: 160, cap: nil, spacing: 10) == 0)
        #expect(ChatBarRoom.composerOffer(nil, parts: 160, cap: nil, spacing: 10) == nil)
        #expect(ChatBarRoom.composerOffer(.infinity, parts: nil, cap: nil, spacing: 10) == nil)
    }

    /// The bar as `ChatBarStack` adds it up, for a composer that shrinks from `ideal` to `least`.
    private func bar(offered: CGFloat, cap: CGFloat?, parts: CGFloat, least: CGFloat, ideal: CGFloat) -> (parts: CGFloat, composer: CGFloat) {
        let offer = ChatBarRoom.composerOffer(offered, parts: parts, cap: cap, spacing: 10) ?? .infinity
        let composer = max(least, min(ideal, offer))
        return (ChatBarRoom.partsHeight(ideal: parts, composer: composer, offered: offered, cap: cap, spacing: 10), composer)
    }

    /// SwiftUI offers a bar the height it just answered with: it must not shrink again, and the
    /// parts never push the composer out.
    @Test(arguments: stride(from: 0, through: 900, by: 30).map { CGFloat($0) })
    func theBarKeepsItsHeightWhenOfferedIt(offered: CGFloat) {
        for cap: CGFloat? in [nil, 0, 120, 180, 300] {
            for parts: CGFloat in [0, 44, 60, 160, 400] {
                for ideal: CGFloat in [100, 160, 340] {
                    let first = bar(offered: offered, cap: cap, parts: parts, least: 100, ideal: ideal)
                    #expect(first.parts >= 0)
                    #expect(first.parts == 0 || first.parts + first.composer + 10 <= offered)
                    let height = ChatBarRoom.barHeight(composer: first.composer, parts: first.parts, spacing: 10)
                    #expect(first.composer > offered || height <= offered)
                    let again = bar(offered: height, cap: cap, parts: parts, least: 100, ideal: ideal)
                    #expect(again == first)
                }
            }
        }
    }

    @Test func partsWithNoRoomTakeTheirGapWithThem() {
        #expect(ChatBarRoom.barHeight(composer: 100, parts: nil, spacing: 10) == 100)
        #expect(ChatBarRoom.barHeight(composer: 100, parts: 0, spacing: 10) == 100)
        #expect(ChatBarRoom.barHeight(composer: 100, parts: 40, spacing: 10) == 150)
    }

    @Test func aLongDraftScrollsInTheRoomThereIs() {
        #expect(ChatBarRoom.fieldHeight(text: 44, line: 22, cap: 260, offered: 300) == 44)
        #expect(ChatBarRoom.fieldHeight(text: 900, line: 22, cap: 260, offered: nil) == 260)
        #expect(ChatBarRoom.fieldHeight(text: 900, line: 22, cap: 260, offered: 80) == 80)
        #expect(ChatBarRoom.fieldHeight(text: 900, line: 22, cap: 260, offered: 0) == 22)
    }

    @Test func theOpenQueueKeepsOneMessageWhole() {
        #expect(ChatBarRoom.openQueueHeight(ideal: 44, offered: 300) == 44)
        #expect(ChatBarRoom.openQueueHeight(ideal: 500, offered: 300) == ChatBarRoom.openQueue)
        #expect(ChatBarRoom.openQueueHeight(ideal: 500, offered: 90) == 90)
        #expect(ChatBarRoom.openQueueHeight(ideal: 500, offered: 0) == 44)
        #expect(ChatBarRoom.openQueueHeight(ideal: 500, offered: nil) == ChatBarRoom.openQueue)
    }
}
