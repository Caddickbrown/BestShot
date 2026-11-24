import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Working copies: what the photo tools make, kept to work on again before
// anything is saved (Dan, 24 Nov). Full-size pixels live on disk in the
// store's folder; only thumbnails are held in memory. Nothing here ever
// writes to Photos or to a source file: sources are only read, and saving
// is a separate step (`WorkingCopyExport`).

/// The tool that made a step. `original` is the photo the first tool opened.
enum WorkingTool: String, Codable, Sendable, CaseIterable {
  case original, multiCrop, glue, antiCrop

  var title: String {
    switch self {
    case .original: return "Original"
    case .multiCrop: return "Multi Crop"
    case .glue: return "Glue"
    case .antiCrop: return "Anti-Crop"
    }
  }
}

/// One version of a working copy: a file in the store and what made it.
struct WorkingStep: Codable, Equatable, Sendable {
  /// The file's name in the store's folder.
  var file: String
  var tool: WorkingTool
  /// The name it would be saved under, without the extension ("IMG_1-2").
  var name: String
  var width: Int
  var height: Int
  var made: Date
}

/// A result being worked on. Its history runs from the original (when it
/// came from one photo) through each tool; `current` is the step in view, so
/// Step Back and Step Forward move along it and Start Again goes to the first.
/// Working on from an earlier step drops the steps after it, as Undo does.
struct WorkingCopy: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  private(set) var steps: [WorkingStep]
  private(set) var current: Int
  /// The format it's saved in: the one chosen in the tool that made it.
  var format: ToolOutputFormat
  var keywords: [String] = []
  /// Folders (Mac): the folder of the photo it came from, where Save puts it.
  var folder: String?
  private(set) var updated: Date

  init(id: UUID = UUID(), steps: [WorkingStep], format: ToolOutputFormat, keywords: [String] = [], folder: String? = nil, now: Date = Date()) {
    precondition(!steps.isEmpty, "A working copy has at least one step.")
    self.id = id
    self.steps = steps
    self.current = steps.count - 1
    self.format = format
    self.keywords = keywords
    self.folder = folder
    self.updated = now
  }

  var step: WorkingStep { steps[current] }
  var name: String { step.name }
  var canStepBack: Bool { current > 0 }
  var canStepForward: Bool { current < steps.count - 1 }
  /// Back to the first step, when it isn't there already.
  var canStartAgain: Bool { current > 0 }
  /// "Original → Multi Crop → Multi Crop", with the step in view marked.
  var historyLine: String {
    steps.enumerated().map { i, s in i == current && steps.count > 1 ? "[\(s.tool.title)]" : s.tool.title }
      .joined(separator: " → ")
  }
  /// The steps up to the one in view: what a copy made from this one inherits.
  var lineage: [WorkingStep] { Array(steps[...current]) }
  /// Every file this copy needs, for the store's clean-up.
  var files: Set<String> { Set(steps.map(\.file)) }

  mutating func stepBack(now: Date = Date()) {
    guard canStepBack else { return }
    current -= 1
    updated = now
  }
  mutating func stepForward(now: Date = Date()) {
    guard canStepForward else { return }
    current += 1
    updated = now
  }
  /// To the first step: the original. Step Forward walks back up the history.
  mutating func startAgain(now: Date = Date()) {
    guard canStartAgain else { return }
    current = 0
    updated = now
  }
  /// A new step on the one in view. Any steps after it are dropped.
  mutating func apply(_ step: WorkingStep, format: ToolOutputFormat? = nil, now: Date = Date()) {
    steps = Array(steps[...current]) + [step]
    current = steps.count - 1
    if let format { self.format = format }
    updated = now
  }
  /// Drops steps whose files are gone (after a crash, say). False when none are left.
  mutating func keepOnly(existing: Set<String>) -> Bool {
    let shown = steps[current]
    let kept = steps.filter { existing.contains($0.file) }
    guard !kept.isEmpty else { return false }
    steps = kept
    current = kept.firstIndex(of: shown) ?? kept.count - 1
    return true
  }
}

/// The working copies on disk: one folder of files and a manifest, `tray.json`,
/// written after every change so a crash or the app being closed loses
/// nothing. Files are shared between copies (siblings share their original),
/// so they're only deleted once nothing refers to them.
final class WorkingCopyStore {
  static let manifestName = "tray.json"
  /// Copies untouched for this long are cleared at launch (Dan: 7 days).
  static let maxAge: TimeInterval = 7 * 24 * 60 * 60

  struct Removed: Equatable, Sendable {
    let index: Int
    let copy: WorkingCopy
  }

  let directory: URL
  private(set) var copies: [WorkingCopy] = []
  /// Multi Crop's progress per source: the sections already cut out.
  var progress: [String: Progress] = [:]
  /// Files no copy uses that are kept anyway: what Undo can bring back.
  var held: Set<String> = []
  /// The manifest couldn't be read: nothing is cleared, in case it can be later.
  private(set) var damaged = false

  struct Progress: Codable, Equatable {
    var taken: [TakenSection]
    var updated: Date
  }

  private struct Manifest: Codable {
    var version = 1
    var copies: [WorkingCopy]
    var progress: [String: Progress]?
  }

  init(directory: URL) throws {
    self.directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    load()
  }

  /// Application Support/Working Copies: not purged by the system the way
  /// tmp and Caches are, and left out of backups.
  static func defaultDirectory() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    var url = base.appendingPathComponent("Working Copies", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
    return url
  }

  func url(_ file: String) -> URL { directory.appendingPathComponent(file) }
  func copy(_ id: UUID) -> WorkingCopy? { copies.first { $0.id == id } }
  func index(of id: UUID) -> Int? { copies.firstIndex { $0.id == id } }

  // MARK: - Files

  /// Puts a file in the store under a new name and says how big it is.
  /// `move` takes it (a tool's made file); otherwise it's copied (an original,
  /// which is only read).
  static func importFile(_ url: URL, into directory: URL, move: Bool) throws -> (file: String, width: Int, height: Int) {
    let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
    let file = "\(UUID().uuidString).\(ext)"
    let target = directory.appendingPathComponent(file)
    if move {
      try FileManager.default.moveItem(at: url, to: target)
    } else {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      try FileManager.default.copyItem(at: url, to: target)
    }
    let (w, h) = uprightSize(target)
    return (file, w, h)
  }

  /// A file's size as it's seen, after its orientation.
  static func uprightSize(_ url: URL) -> (Int, Int) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { return (0, 0) }
    let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
    return (5...8).contains(orientation) ? (h, w) : (w, h)
  }

  // MARK: - Changes

  func insert(_ new: [WorkingCopy], at index: Int? = nil) {
    let at = min(max(index ?? copies.count, 0), copies.count)
    copies.insert(contentsOf: new, at: at)
  }
  func replace(_ copy: WorkingCopy) {
    guard let i = index(of: copy.id) else { return }
    copies[i] = copy
  }
  /// Takes copies out, in tray order, saying where each was for `restore`.
  @discardableResult
  func remove(_ ids: Set<UUID>) -> [Removed] {
    let removed = copies.enumerated().filter { ids.contains($0.element.id) }.map { Removed(index: $0.offset, copy: $0.element) }
    copies.removeAll { ids.contains($0.id) }
    return removed
  }
  /// Puts removed copies back where they were.
  func restore(_ removed: [Removed]) {
    for r in removed.sorted(by: { $0.index < $1.index }) where index(of: r.copy.id) == nil {
      copies.insert(r.copy, at: min(r.index, copies.count))
    }
  }
  func move(_ id: UUID, by delta: Int) {
    guard let i = index(of: id) else { return }
    let j = i + delta
    guard copies.indices.contains(j) else { return }
    copies.swapAt(i, j)
  }

  // MARK: - Disk

  func persist() throws {
    let data = try JSONEncoder().encode(Manifest(copies: copies, progress: progress.isEmpty ? nil : progress))
    try data.write(to: url(Self.manifestName), options: .atomic)
  }

  private func load() {
    let manifest = url(Self.manifestName)
    guard FileManager.default.fileExists(atPath: manifest.path) else { return }
    do {
      let decoded = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
      let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
      copies = decoded.copies.compactMap { copy in
        var copy = copy
        return copy.keepOnly(existing: existing) ? copy : nil
      }
      progress = decoded.progress ?? [:]
    } catch {
      damaged = true
    }
  }

  /// Deletes every file no copy uses and Undo isn't holding.
  func collectGarbage() {
    guard !damaged else { return }
    let used = copies.reduce(into: held) { $0.formUnion($1.files) }
    for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    where name != Self.manifestName && !used.contains(name) {
      try? FileManager.default.removeItem(at: url(name))
    }
  }

  /// Clears copies not touched in `age`, and their files. Returns how many went.
  @discardableResult
  func purge(olderThan age: TimeInterval = maxAge, now: Date = Date()) -> Int {
    let old = Set(copies.filter { now.timeIntervalSince($0.updated) > age }.map(\.id))
    remove(old)
    progress = progress.filter { now.timeIntervalSince($0.value.updated) <= age }
    collectGarbage()
    return old.count
  }

  /// What the folder holds, in bytes.
  func bytesUsed() -> Int64 {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.reduce(Int64(0)) { total, name in
      let size = (try? url(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
      return total + Int64(size)
    }
  }
}

/// Saving a working copy: its file in view, in the format it's saved as.
/// Working copies are kept as PNG so cropping again and again loses nothing;
/// the JPEG (or HEIC, TIFF) is only written here, once, with the metadata the
/// tool gave it. Lossy formats lose alpha, flattened onto white.
enum WorkingCopyExport {
  static func render(_ source: URL, name: String, format: ToolOutputFormat, to directory: URL) throws -> URL {
    let out = directory.appendingPathComponent("\(name).\(format.ext)")
    if format.ext == source.pathExtension.lowercased() {
      try FileManager.default.copyItem(at: source, to: out)
      return out
    }
    guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
      var image = CGImageSourceCreateImageAtIndex(input, 0, nil)
    else { throw MediaToolError.message("This working copy can't be read any more.") }
    let alpha: [CGImageAlphaInfo] = [.premultipliedLast, .premultipliedFirst, .last, .first]
    if format.lossy, alpha.contains(image.alphaInfo) {
      let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
      guard let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { throw MediaToolError.message("Not enough memory to flatten this image.") }
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      if let flat = context.makeImage() { image = flat }
    }
    guard let dest = CGImageDestinationCreateWithURL(out as CFURL, format.type.identifier as CFString, 1, nil) else {
      throw MediaToolError.message("\(format.title) can't be written here. Choose JPEG in the options.")
    }
    var options: [CFString: Any] = [:]
    if format.lossy { options[kCGImageDestinationLossyCompressionQuality] = 0.92 }
    if let meta = CGImageSourceCopyMetadataAtIndex(input, 0, nil) {
      CGImageDestinationAddImageAndMetadata(dest, image, meta, options as CFDictionary)
    } else {
      CGImageDestinationAddImage(dest, image, options as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else {
      try? FileManager.default.removeItem(at: out)
      throw MediaToolError.message("Couldn't write the \(format.title). Check free storage.")
    }
    return out
  }

  /// `stem.ext`, or `stem-2.ext` and on, so nothing in `taken` is replaced.
  /// Compares without the extension and case, as the core's naming does.
  static func uniqueName(_ stem: String, ext: String, taken: [String]) -> String {
    let used = Set(taken.map { ($0 as NSString).deletingPathExtension.lowercased() })
    var name = stem
    var n = 2
    while used.contains(name.lowercased()) {
      name = "\(stem)-\(n)"
      n += 1
    }
    return "\(name).\(ext)"
  }

  static func thumbnail(_ url: URL, side: Int = 320) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: side,
      ] as CFDictionary)
  }
}
