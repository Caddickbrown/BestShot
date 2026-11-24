import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import BestShot

/// Anti-Crop in place: cut → the new photo shown → cut again → undo, redo,
/// revert → export, and the draft that survives the app being closed.
@MainActor
final class AntiCropInPlaceTests: XCTestCase {
  private var made: [URL] = []

  override func tearDown() {
    for url in made { try? FileManager.default.removeItem(at: url) }
    made = []
    super.tearDown()
  }

  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("BestShot-ac-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    made.append(url)
    return url
  }

  /// Rows coloured by row number, so what's kept can be checked.
  private func photo(_ w: Int, _ h: Int, to url: URL) throws {
    var pixels: [UInt8] = []
    for y in 0..<h { for _ in 0..<w { pixels += [UInt8(y * 4), 80, 160, 255] } }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    let image = try XCTUnwrap(CGImage(
      width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
  }

  private func size(_ url: URL) throws -> (Int, Int) {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
  }

  private func until(_ condition: () -> Bool, line: UInt = #line) async throws {
    let end = Date().addingTimeInterval(60)
    while !condition() {
      if Date() > end {
        XCTFail("timed out waiting (line \(line))")
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private func band(_ session: AntiCropSession, rows: ClosedRange<Int>) {
    session.edit.axis = "horizontal"
    session.edit.remove_start_px = rows.lowerBound
    session.edit.remove_end_px = rows.upperBound
  }

  func testCutShowsTheNewPhotoThenCutAgainUndoRedoRevertAndExport() async throws {
    let original = try folder().appendingPathComponent("Beach.png")
    try photo(40, 60, to: original)
    let bytes = try Data(contentsOf: original)
    let session = AntiCropSession(draft: AntiCropDraft(directory: try folder()))
    session.open(original)
    try await until { session.source != nil && !session.busy }
    XCTAssertEqual(session.source?.height, 60)
    XCTAssertFalse(session.isDirty)

    band(session, rows: 10...30)
    session.cut()
    try await until { session.cuts == 1 && !session.busy }
    XCTAssertNil(session.error)
    XCTAssertEqual(session.source?.height, 40, "the band is gone and the joined photo is what's shown")
    XCTAssertEqual(session.source?.width, 40)
    XCTAssertTrue(session.isDirty)

    band(session, rows: 5...15)
    session.cut()
    try await until { session.cuts == 2 && !session.busy }
    XCTAssertEqual(session.source?.height, 30, "cut again, on the new photo")

    session.undo()
    try await until { session.cuts == 1 && !session.busy }
    XCTAssertEqual(session.source?.height, 40)
    XCTAssertTrue(session.canRedo)
    session.redo()
    try await until { session.cuts == 2 && !session.busy }
    XCTAssertEqual(session.source?.height, 30)
    session.revert()
    try await until { session.cuts == 0 && !session.busy }
    XCTAssertEqual(session.source?.height, 60, "back to the original")
    session.redo()
    try await until { session.cuts == 1 && !session.busy }

    // A cut from an earlier step drops the ones after it.
    band(session, rows: 1...21)
    session.cut()
    try await until { session.cuts == 2 && !session.busy }
    XCTAssertEqual(session.source?.height, 20)
    XCTAssertFalse(session.canRedo)

    let file = try session.exportFile()
    XCTAssertEqual(file.lastPathComponent, "Beach-anticrop.png")
    XCTAssertEqual(try size(file).1, 20, "Export saves the photo as it is now")
    session.markExported()
    XCTAssertFalse(session.isDirty)
    XCTAssertEqual(try Data(contentsOf: original), bytes, "the original is never written")
  }

  func testUnexportedCutsSurviveTheAppClosing() async throws {
    let original = try folder().appendingPathComponent("Pier.png")
    try photo(30, 50, to: original)
    let draftFolder = try folder()
    let first = AntiCropSession(draft: AntiCropDraft(directory: draftFolder))
    XCTAssertNil(first.waitingDraft)
    first.open(original)
    try await until { first.source != nil && !first.busy }
    XCTAssertNil(AntiCropSession(draft: AntiCropDraft(directory: draftFolder)).waitingDraft, "nothing to carry on with yet")
    band(first, rows: 10...20)
    first.cut()
    try await until { first.cuts == 1 && !first.busy }

    // The app closed and opened again.
    let again = AntiCropSession(draft: AntiCropDraft(directory: draftFolder))
    let waiting = try XCTUnwrap(again.waitingDraft)
    XCTAssertEqual(waiting.name, "Pier.png")
    XCTAssertEqual(waiting.position, 1)
    again.resume()
    try await until { again.source != nil && !again.busy }
    XCTAssertEqual(again.source?.height, 40)
    XCTAssertEqual(again.cuts, 1)
    XCTAssertTrue(again.isDirty)
    again.undo()
    try await until { again.cuts == 0 && !again.busy }
    XCTAssertEqual(again.source?.height, 50, "the history came back too")

    again.startFresh()
    XCTAssertNil(AntiCropSession(draft: AntiCropDraft(directory: draftFolder)).waitingDraft)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: draftFolder.path), [], "Start fresh clears the draft")
  }

  func testAnExportedDraftIsNotOfferedAgain() async throws {
    let original = try folder().appendingPathComponent("Dock.png")
    try photo(20, 40, to: original)
    let draftFolder = try folder()
    let session = AntiCropSession(draft: AntiCropDraft(directory: draftFolder))
    session.open(original)
    try await until { session.source != nil && !session.busy }
    band(session, rows: 5...10)
    session.cut()
    try await until { session.cuts == 1 && !session.busy }
    session.markExported()
    XCTAssertNil(AntiCropSession(draft: AntiCropDraft(directory: draftFolder)).waitingDraft)
  }

  func testReplaceOriginalNeedsSomewhereToWriteBack() {
    let session = AntiCropSession(draft: AntiCropDraft(directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("BestShot-ac-\(UUID().uuidString)")))
    XCTAssertFalse(session.replaceOriginal, "off unless chosen")
    XCTAssertFalse(session.canReplaceOriginal)
    XCTAssertEqual(ToolOutputFormat.from(extension: "JPG"), .jpeg)
    XCTAssertEqual(ToolOutputFormat.from(extension: "heic"), .heic)
    XCTAssertEqual(ToolOutputFormat.from(extension: "tif"), .tiff)
  }
}
