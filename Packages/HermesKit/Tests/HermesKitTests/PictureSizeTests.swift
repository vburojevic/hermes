import Foundation
import Testing
@testable import HermesKit

/// A picture shown in a small square decodes at the size it's drawn, never blurrier than that
/// square and never larger than the picture itself or `RemotePicture.maxPixelSize`.
@Suite("Picture decode size")
struct PictureSizeTests {
    @Test func withoutASquareItDecodesAtTheLargestPlace() {
        #expect(RemotePicture.pixelSize(filling: nil, of: (4000, 3000)) == RemotePicture.maxPixelSize)
        #expect(RemotePicture.pixelSize(filling: 120, of: nil) == RemotePicture.maxPixelSize)
    }

    @Test func aSquarePictureDecodesAtTheSquare() {
        #expect(RemotePicture.pixelSize(filling: 108, of: (4000, 4000)) == 108)
    }

    @Test func aWidePictureKeepsItsShortSideCoveringTheSquare() {
        // 2:1, filling 360 px: the short side must reach 360, so the long side decodes at 720.
        #expect(RemotePicture.pixelSize(filling: 360, of: (4000, 2000)) == 720)
        #expect(RemotePicture.pixelSize(filling: 360, of: (2000, 4000)) == 720)
    }

    @Test func itNeverDecodesLargerThanThePictureOrTheCap() {
        #expect(RemotePicture.pixelSize(filling: 360, of: (200, 100)) == 200)
        #expect(RemotePicture.pixelSize(filling: 1500, of: (8000, 1000)) == RemotePicture.maxPixelSize)
    }

    @Test func aDecodedPictureIsNoLargerThanItsSquareNeeds() throws {
        let image = try RemotePicture.decode(ImageRedirectTests.png, filling: 1)
        #expect(image.width == 1 && image.height == 1)
    }

    @Test func requestIdentityTracksDisplayScaleAndSizeForSameURL() throws {
        let url = try #require(URL(string: "https://example.com/avatar.png"))
        let at1x = RemotePicture.Request(url: url, filling: 44, scale: 1)
        let at2x = RemotePicture.Request(url: url, filling: 44, scale: 2)
        let larger = RemotePicture.Request(url: url, filling: 96, scale: 2)
        let full = RemotePicture.Request(url: url, filling: nil, scale: 2)

        #expect(at1x.side == 44)
        #expect(at2x.side == 88)
        #expect(larger.side == 192)
        #expect(full.side == nil)
        #expect(at1x != at2x)
        #expect(at2x != larger)
        #expect(larger != full)
        #expect(at2x == RemotePicture.Request(url: url, filling: 44, scale: 2))
    }
}
