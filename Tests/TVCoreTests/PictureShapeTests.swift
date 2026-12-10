import CoreGraphics
import Testing
@testable import TVCore

@Test func pictureShapeTurnsByTheTrackTransform() {
    let stored = CGSize(width: 1920, height: 1080)
    #expect(PictureShape.shown(natural: stored, transform: .identity) == stored)
    // A portrait clip stored on its side, as phones record them: a quarter turn either way stands it up.
    let quarter = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
    #expect(PictureShape.shown(natural: stored, transform: quarter) == CGSize(width: 1080, height: 1920))
    #expect(PictureShape.shown(natural: stored, transform: CGAffineTransform(rotationAngle: -.pi / 2)).height.rounded() == 1920)
    // Upside down stays wide.
    #expect(PictureShape.shown(natural: stored, transform: CGAffineTransform(rotationAngle: .pi)).width.rounded() == 1920)
}

@Test func pictureShapeDecidesWhichWayFullScreenTurns() {
    #expect(PictureShape.landscape(CGSize(width: 1920, height: 1080)) == true)
    #expect(PictureShape.landscape(CGSize(width: 1080, height: 1920)) == false)
    #expect(PictureShape.landscape(CGSize(width: 720, height: 720)) == true)
    #expect(PictureShape.landscape(.zero) == nil)
}

@Test func pictureShapePrefersTheTracksTurnedSize() {
    // The file's track says it stands upright although the player reports the stored size.
    #expect(PictureShape.landscape(track: CGSize(width: 1080, height: 1920), presented: CGSize(width: 1920, height: 1080)) == false)
    // HLS has no track: the player's size decides.
    #expect(PictureShape.landscape(track: nil, presented: CGSize(width: 360, height: 640)) == false)
    #expect(PictureShape.landscape(track: .zero, presented: CGSize(width: 1280, height: 720)) == true)
    #expect(PictureShape.landscape(track: nil, presented: .zero) == nil)
}

@Test func pictureShapeGivesAFullWidthPlayerThePicturesHeight() {
    #expect(abs(PictureShape.height(forWidth: 400, picture: CGSize(width: 4, height: 3)) - 300) < 0.0001)
    #expect(abs(PictureShape.height(forWidth: 405, picture: CGSize(width: 9, height: 16)) - 720) < 0.0001)
    #expect(abs(PictureShape.height(forWidth: 700, picture: CGSize(width: 21, height: 9)) - 300) < 0.0001)
}

@Test func pictureShapeKeepsTheSixteenByNinePlaceUntilThePictureSizeArrives() {
    let fallback = PictureShape.height(forWidth: 390, picture: .zero)
    let invalidSize = PictureShape.height(forWidth: 390, picture: CGSize(width: CGFloat.infinity, height: 1))
    #expect(abs(fallback - 390 * 9.0 / 16.0) < 0.0001)
    #expect(abs(invalidSize - fallback) < 0.0001)
    #expect(PictureShape.height(forWidth: 0, picture: CGSize(width: 1920, height: 1080)) == 0)
}
