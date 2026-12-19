import XCTest
import Photos
@testable import BestShot

/// What Triage's Share hands the share sheet: the current version of the photo's
/// own file, a Live Photo's still and movie together, a video as the video.
final class PhotoShareTests: XCTestCase {
    private typealias R = PhotoShare.Resource

    func testAPhotoGoesAsItsOriginal() {
        let resources = [R(type: .photo, filename: "IMG_1.HEIC"), R(type: .adjustmentData, filename: "Adjustments.plist")]
        XCTAssertEqual(PhotoShare.pick(resources, kind: .photo), [0])
    }

    func testAnEditedPhotoGoesAsItsEdit() {
        let resources = [R(type: .photo, filename: "IMG_1.HEIC"), R(type: .fullSizePhoto, filename: "FullSizeRender.jpg")]
        XCTAssertEqual(PhotoShare.pick(resources, kind: .photo), [1])
        XCTAssertEqual(PhotoShare.filename(for: resources[1], original: "IMG_1.HEIC"), "IMG_1.jpg",
                       "the original's name, the edit's type")
    }

    func testALivePhotoGoesAsStillAndMovie() {
        let resources = [R(type: .photo, filename: "IMG_2.HEIC"), R(type: .pairedVideo, filename: "IMG_2.MOV")]
        XCTAssertEqual(PhotoShare.pick(resources, kind: .live), [0, 1])
        XCTAssertEqual(PhotoShare.filename(for: resources[1], original: "IMG_2.HEIC"), "IMG_2.MOV")
    }

    func testAnEditedLivePhotoGoesAsItsEdits() {
        let resources = [R(type: .photo, filename: "IMG_3.HEIC"), R(type: .pairedVideo, filename: "IMG_3.MOV"),
                         R(type: .fullSizePhoto, filename: "FullSizeRender.heic"),
                         R(type: .fullSizePairedVideo, filename: "FullSizeRender.mov")]
        XCTAssertEqual(PhotoShare.pick(resources, kind: .live), [2, 3])
    }

    func testAVideoGoesAsTheVideo() {
        let resources = [R(type: .video, filename: "IMG_4.MOV")]
        XCTAssertEqual(PhotoShare.pick(resources, kind: .video), [0])
        XCTAssertEqual(PhotoShare.pick([R(type: .video, filename: "a.mov"), R(type: .fullSizeVideo, filename: "b.mov")],
                                       kind: .video), [1])
    }

    func testNothingToShareIsEmpty() {
        XCTAssertEqual(PhotoShare.pick([R(type: .adjustmentData, filename: "x.plist")], kind: .photo), [])
    }
}
