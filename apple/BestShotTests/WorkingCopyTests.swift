import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import BestShot

/// Working copies: each copy's history and its Undo, the store on disk
/// (manifest, shared files, clean-up, the 7-day purge), the tray's discard
/// and save, and Multi Crop cropping its own result again.
@MainActor
final class WorkingCopyTests: XCTestCase {
  private var made: [URL] = []

  override func tearDown() {
    for url in made { try? FileManager.default.removeItem(at: url) }
    made = []
    super.tearDown()
  }

  // MARK: - History

  private func step(_ file: String, _ tool: WorkingTool, _ name: String = "IMG") -> WorkingStep {
    WorkingStep(file: file, tool: tool, name: name, width: 10, height: 10, made: Date(timeIntervalSince1970: 0))
  }

  func testHistoryStepsBackForwardAndStartsAgain() {
    var copy = WorkingCopy(steps: [step("o", .original), step("a", .multiCrop, "IMG-1")], format: .jpeg)
    XCTAssertEqual(copy.name, "IMG-1")
    XCTAssertEqual(copy.historyLine, "Original → [Multi Crop]")
    copy.apply(step("b", .multiCrop, "IMG-1-1"))
    XCTAssertEqual(copy.steps.map(\.file), ["o", "a", "b"])
    XCTAssertEqual(copy.current, 2)
    XCTAssertFalse(copy.canStepForward)

    copy.stepBack()
    XCTAssertEqual(copy.step.file, "a")
    XCTAssertTrue(copy.canStepForward)
    copy.startAgain()
    XCTAssertEqual(copy.step.tool, .original)
    XCTAssertFalse(copy.canStepBack)
    XCTAssertFalse(copy.canStartAgain)
    copy.stepBack()
    XCTAssertEqual(copy.current, 0, "nothing before the original")
    copy.stepForward()
    copy.stepForward()
    XCTAssertEqual(copy.step.file, "b", "Step Forward walks back up after Start Again")
    copy.stepForward()
    XCTAssertEqual(copy.current, 2)
  }

  func testWorkingOnFromAnEarlierStepDropsTheLaterOnes() {
    var copy = WorkingCopy(steps: [step("o", .original), step("a", .multiCrop), step("b", .multiCrop)], format: .jpeg)
    copy.stepBack()
    XCTAssertEqual(copy.lineage.map(\.file), ["o", "a"])
    copy.apply(step("c", .antiCrop), format: .png)
    XCTAssertEqual(copy.steps.map(\.file), ["o", "a", "c"])
    XCTAssertEqual(copy.format, .png)
    XCTAssertEqual(copy.files, ["o", "a", "c"])
  }

  func testAGlueHasNoOriginalToStartAgainFrom() {
    var copy = WorkingCopy(steps: [step("g", .glue)], format: .jpeg)
    XCTAssertFalse(copy.canStartAgain)
    XCTAssertEqual(copy.historyLine, "Glue")
    copy.startAgain()
    XCTAssertEqual(copy.step.file, "g")
  }

  func testStepsWhoseFilesAreGoneAreDropped() {
    var copy = WorkingCopy(steps: [step("o", .original), step("a", .multiCrop), step("b", .multiCrop)], format: .jpeg)
    copy.stepBack()
    XCTAssertTrue(copy.keepOnly(existing: ["a", "b"]))
    XCTAssertEqual(copy.steps.map(\.file), ["a", "b"])
    XCTAssertEqual(copy.step.file, "a", "the step in view stays in view")
    XCTAssertFalse(copy.keepOnly(existing: []))
  }

  // MARK: - The store

  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("BestShot-wc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    made.append(url)
    return url
  }

  private func png(_ w: Int, _ h: Int, alpha: UInt8 = 255, date: String? = nil, to url: URL) throws {
    var pixels: [UInt8] = []
    for y in 0..<h { for x in 0..<w { pixels += [UInt8(x * 7 % 256), UInt8(y * 5 % 256), 90, alpha] } }
    // Premultiplied: colour can't exceed alpha.
    if alpha < 255 { pixels = pixels.enumerated().map { $0.offset % 4 == 3 ? $0.element : min($0.element, alpha) } }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    let image = try XCTUnwrap(CGImage(
      width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    let meta = CGImageMetadataCreateMutable()
    if let date {
      _ = CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, date as CFString)
    }
    CGImageDestinationAddImageAndMetadata(dest, image, meta, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
  }

  func testTheManifestSurvivesAReopen() throws {
    let dir = try folder()
    let src = try folder().appendingPathComponent("a.png")
    try png(12, 8, to: src)
    let store = try WorkingCopyStore(directory: dir)
    let stored = try WorkingCopyStore.importFile(src, into: dir, move: false)
    XCTAssertEqual(stored.width, 12)
    XCTAssertEqual(stored.height, 8)
    XCTAssertTrue(FileManager.default.fileExists(atPath: src.path), "an original is copied, never moved")
    let copy = WorkingCopy(steps: [WorkingStep(file: stored.file, tool: .multiCrop, name: "a-1", width: 12, height: 8, made: Date())],
                           format: .heic, keywords: ["k"], folder: "/tmp/x")
    store.insert([copy])
    try store.persist()

    let again = try WorkingCopyStore(directory: dir)
    XCTAssertEqual(again.copies, [copy], "a crash or a closed app loses nothing")
    XCTAssertGreaterThan(again.bytesUsed(), 0)
  }

  func testSharedFilesGoOnlyWhenNothingUsesThem() throws {
    let dir = try folder()
    let store = try WorkingCopyStore(directory: dir)
    for name in ["o.png", "a.png", "b.png", "stray.png"] {
      FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data([1, 2, 3]))
    }
    let a = WorkingCopy(steps: [step("o.png", .original), step("a.png", .multiCrop)], format: .jpeg)
    let b = WorkingCopy(steps: [step("o.png", .original), step("b.png", .multiCrop)], format: .jpeg)
    store.insert([a, b])
    store.collectGarbage()
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stray.png").path))

    let removed = store.remove([a.id])
    store.held = a.files
    store.collectGarbage()
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.png").path), "held for Undo")
    store.restore(removed)
    XCTAssertEqual(store.copies.map(\.id), [a.id, b.id], "back where it was")

    store.remove([a.id])
    store.held = []
    store.collectGarbage()
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.png").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("o.png").path), "the sibling still needs the original")
    store.remove([b.id])
    store.collectGarbage()
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != WorkingCopyStore.manifestName }, [])
  }

  func testCopiesOlderThanSevenDaysAreClearedAtLaunch() throws {
    let dir = try folder()
    let store = try WorkingCopyStore(directory: dir)
    FileManager.default.createFile(atPath: dir.appendingPathComponent("old.png").path, contents: Data([1]))
    FileManager.default.createFile(atPath: dir.appendingPathComponent("new.png").path, contents: Data([1]))
    let now = Date()
    let old = WorkingCopy(steps: [step("old.png", .glue)], format: .jpeg, now: now.addingTimeInterval(-8 * 24 * 3600))
    let fresh = WorkingCopy(steps: [step("new.png", .glue)], format: .jpeg, now: now.addingTimeInterval(-6 * 24 * 3600))
    store.insert([old, fresh])
    XCTAssertEqual(store.purge(now: now), 1)
    XCTAssertEqual(store.copies.map(\.id), [fresh.id])
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("old.png").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("new.png").path))
  }

  func testADamagedManifestClearsNothing() throws {
    let dir = try folder()
    FileManager.default.createFile(atPath: dir.appendingPathComponent("keep.png").path, contents: Data([1]))
    try Data("not json".utf8).write(to: dir.appendingPathComponent(WorkingCopyStore.manifestName))
    let store = try WorkingCopyStore(directory: dir)
    XCTAssertTrue(store.damaged)
    store.collectGarbage()
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("keep.png").path))
  }

  func testAReopenDropsCopiesWhoseFilesWentMissing() throws {
    let dir = try folder()
    let store = try WorkingCopyStore(directory: dir)
    FileManager.default.createFile(atPath: dir.appendingPathComponent("here.png").path, contents: Data([1]))
    store.insert([WorkingCopy(steps: [step("here.png", .glue)], format: .jpeg), WorkingCopy(steps: [step("gone.png", .glue)], format: .jpeg)])
    try store.persist()
    XCTAssertEqual(try WorkingCopyStore(directory: dir).copies.map(\.step.file), ["here.png"])
  }

  // MARK: - Saving

  func testSavingWritesTheChosenFormatWithMetadataAndAlphaFlattened() throws {
    let dir = try folder()
    let src = dir.appendingPathComponent("w.png")
    try png(16, 10, alpha: 0, date: "2020:01:02 03:04:05", to: src)
    let out = try WorkingCopyExport.render(src, name: "Scan-1", format: .jpeg, to: try folder())
    XCTAssertEqual(out.lastPathComponent, "Scan-1.jpg")
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
    XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
    let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    let exif = try XCTUnwrap(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
    XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2020:01:02 03:04:05")
    // Transparent pixels become white, not black.
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: -8, y: -5, width: 16, height: 10))
    XCTAssertGreaterThan(pixel[0], 240)

    let kept = try WorkingCopyExport.render(src, name: "Scan-2", format: .png, to: try folder())
    XCTAssertEqual(try Data(contentsOf: kept), try Data(contentsOf: src), "PNG is saved as it was kept")
  }

  func testNamesNeverReplaceWhatsThere() {
    XCTAssertEqual(WorkingCopyExport.uniqueName("IMG-1", ext: "jpg", taken: []), "IMG-1.jpg")
    XCTAssertEqual(WorkingCopyExport.uniqueName("IMG-1", ext: "jpg", taken: ["img-1.HEIC", "IMG-1-2.jpg"]), "IMG-1-3.jpg")
  }

  func testFoldersSavesBesideEachCopysOwnPhoto() {
    let root = URL(fileURLWithPath: "/Photos/Scans")
    XCTAssertEqual(WorkingCopies.destination(for: "/Photos/Scans/1987", in: root).path, "/Photos/Scans/1987")
    XCTAssertEqual(WorkingCopies.destination(for: "/Photos/Other", in: root).path, "/Photos/Scans")
    XCTAssertEqual(WorkingCopies.destination(for: nil, in: root).path, "/Photos/Scans")
  }

  // MARK: - The tray

  private func tray() throws -> (WorkingCopies, URL) {
    let dir = try folder()
    return (WorkingCopies(store: try WorkingCopyStore(directory: dir)), dir)
  }

  private func madeFile(_ name: String) throws -> URL {
    let url = try folder().appendingPathComponent("\(name).png")
    try png(8, 6, to: url)
    return url
  }

  func testMakeAddsCopiesAndCroppingOneAgainAddsAStep() throws {
    let (tray, dir) = try tray()
    let original = try WorkingCopies.keepOriginal(try madeFile("IMG"), name: "IMG", in: dir)
    let ids = tray.add(made: [(try madeFile("x"), "IMG-1"), (try madeFile("y"), "IMG-2")], tool: .multiCrop,
                       lineage: [original], format: .jpeg, keywords: ["k"], folder: nil)
    XCTAssertEqual(tray.copies.map(\.name), ["IMG-1", "IMG-2"], "in Renumber's order")
    XCTAssertEqual(tray.copies[0].steps.map(\.tool), [.original, .multiCrop])
    XCTAssertEqual(tray.copies[0].steps[0].file, tray.copies[1].steps[0].file, "siblings share the original")

    let first = try XCTUnwrap(tray.copy(ids[0]))
    tray.add(made: [(try madeFile("z"), "IMG-1-1"), (try madeFile("w"), "IMG-1-2")], tool: .multiCrop,
             lineage: first.lineage, format: .jpeg, keywords: [], folder: nil, replacing: first.id)
    XCTAssertEqual(tray.copies.map(\.name), ["IMG-1-1", "IMG-1-2", "IMG-2"])
    let again = try XCTUnwrap(tray.copy(first.id))
    XCTAssertEqual(again.steps.count, 3, "original → crop → crop")
    XCTAssertEqual(again.keywords, ["k"])
    XCTAssertEqual(tray.copies[1].steps.count, 3, "the new sibling carries the history too")

    tray.stepBack(first.id)
    XCTAssertEqual(tray.copy(first.id)?.name, "IMG-1")
    tray.startAgain(first.id)
    XCTAssertEqual(tray.copy(first.id)?.step.tool, .original)
    tray.stepForward(first.id)
    XCTAssertEqual(tray.copy(first.id)?.name, "IMG-1")
    XCTAssertGreaterThan(tray.bytes, 0)
  }

  func testDiscardHasUndoAndClearsFilesOnceItCantBeUndone() throws {
    let (tray, dir) = try tray()
    let ids = tray.add(made: [(try madeFile("a"), "A"), (try madeFile("b"), "B")], tool: .glue, lineage: [], format: .jpeg,
                       keywords: [], folder: nil)
    let fileA = try XCTUnwrap(tray.copy(ids[0])).step.file
    tray.discard([ids[0]])
    XCTAssertEqual(tray.copies.map(\.name), ["B"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(fileA).path), "kept for Undo")
    tray.undoDiscard()
    XCTAssertEqual(tray.copies.map(\.name), ["A", "B"])

    tray.discard(Set(ids))
    XCTAssertTrue(tray.isEmpty)
    tray.undoDiscard()
    XCTAssertEqual(tray.copies.count, 2, "Discard All comes back in one Undo")

    tray.discard([ids[0]])
    for _ in 0..<WorkingCopies.undoLimit {
      let more = tray.add(made: [(try madeFile("m"), "M")], tool: .glue, lineage: [], format: .jpeg, keywords: [], folder: nil)
      tray.discard(Set(more))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(fileA).path), "too far back to undo")
  }

  func testSaveToAFolderNamesThemAndTakesThemOutOfTheTray() async throws {
    let (tray, dir) = try tray()
    let target = try folder()
    FileManager.default.createFile(atPath: target.appendingPathComponent("IMG-1.jpg").path, contents: Data([9]))
    tray.add(made: [(try madeFile("a"), "IMG-1"), (try madeFile("b"), "IMG-2")], tool: .multiCrop, lineage: [], format: .jpeg,
             keywords: [], folder: nil)
    let saved = await tray.save(tray.copies.map(\.id), to: .folder(target))
    XCTAssertEqual(saved.map(\.lastPathComponent), ["IMG-1-2.jpg", "IMG-2.jpg"])
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("IMG-1.jpg")), Data([9]), "nothing replaced")
    XCTAssertTrue(tray.isEmpty)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != WorkingCopyStore.manifestName }, [],
                   "saved copies' temp files are cleared")
  }

  func testAToolTakesWhatWasSentToIt() throws {
    let (tray, _) = try tray()
    let ids = tray.add(made: [(try madeFile("a"), "A"), (try madeFile("b"), "B")], tool: .glue, lineage: [], format: .jpeg,
                       keywords: [], folder: nil)
    tray.send(ids, to: .glue)
    XCTAssertEqual(tray.take(for: .multiCrop).count, 0, "only the tool it was sent to")
    XCTAssertEqual(tray.take(for: .glue).map(\.name), ["A", "B"])
    XCTAssertNil(tray.pending)
  }

  // MARK: - Keys

  func testOptionReturnIsTheOneStepMakeAndSave() {
    XCTAssertEqual(MultiCropKeymap.command(key: .return, characters: "\r", modifiers: []), .make)
    XCTAssertEqual(MultiCropKeymap.command(key: .return, characters: "\r", modifiers: .option), .makeAndSave)
    XCTAssertEqual(GlueKeymap.command(key: .return, characters: "\r", modifiers: [], vertical: false, free: false), .glue)
    XCTAssertEqual(GlueKeymap.command(key: .return, characters: "\r", modifiers: .option, vertical: false, free: false), .glueAndSave)
    #if os(macOS)
    XCTAssertEqual(FolderKeymap.command(key: KeyEquivalent("v"), characters: "√", modifiers: [.command, .option], on: .grid), .workingCopies)
    XCTAssertEqual(FolderKeymap.command(key: KeyEquivalent("c"), characters: "ç", modifiers: [.command, .option], on: .loupe), .multiCrop)
    #endif
  }

  // MARK: - Multi Crop, again and again

  func testMultiCropCropsItsOwnResultAgainWithoutSavingAnything() async throws {
    let shared = WorkingCopies.shared
    shared.finish(saved: Set(shared.copies.map(\.id)))
    let sourceFolder = try folder()
    let source = sourceFolder.appendingPathComponent("Sheet.png")
    try png(80, 60, to: source)
    let before = try Data(contentsOf: source)

    let session = MultiCropSession()
    session.open(source)
    try await until { session.source != nil }
    try await settle(session)
    session.edit.boxes = [CropBoxModel.rect(id: "a", CGRect(x: 0, y: 0, width: 40, height: 30)),
                          CropBoxModel.rect(id: "b", CGRect(x: 40, y: 30, width: 40, height: 30))]
    session.edit.trim = 0
    session.make()
    try await until { shared.copies.count == 2 }
    try await settle(session)
    XCTAssertNil(session.error)
    XCTAssertEqual(shared.copies.map(\.name), ["Sheet-1", "Sheet-2"])
    XCTAssertEqual(shared.copies[0].step.width, 40)
    XCTAssertTrue(session.results.isEmpty, "nothing to save yet: they're working copies")

    let first = shared.copies[0]
    session.openCopy(first)
    try await until { session.sourceCopy == first.id }
    try await settle(session)
    session.edit.boxes = [CropBoxModel.rect(id: "c", CGRect(x: 10, y: 5, width: 24, height: 18))]
    session.edit.trim = 0
    XCTAssertNotNil(session.plan, session.validation ?? "no plan")
    XCTAssertFalse(session.busy)
    session.make()
    try await until { shared.copy(first.id)?.steps.count == 3 || session.error != nil }
    try await settle(session)
    XCTAssertNil(session.error)
    XCTAssertEqual(session.edit.boxes.map(\.id), ["c"])
    let again = try XCTUnwrap(shared.copy(first.id))
    XCTAssertEqual(again.name, "Sheet-1-1")
    XCTAssertEqual(again.steps.map(\.tool), [.original, .multiCrop, .multiCrop])
    XCTAssertEqual(again.step.width, 24)
    XCTAssertEqual(shared.copies.count, 2)
    XCTAssertEqual(try Data(contentsOf: source), before, "the original is never touched")
    shared.finish(saved: Set(shared.copies.map(\.id)))
  }

  /// Opening runs Find straight after, so wait until nothing's been busy for a while.
  private func settle(_ session: MultiCropSession) async throws {
    var quiet = 0
    try await until {
      quiet = session.busy ? 0 : quiet + 1
      return quiet > 15
    }
  }

  private func until(_ condition: () -> Bool, timeout: TimeInterval = 20) async throws {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > end {
        XCTFail("timed out waiting")
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
