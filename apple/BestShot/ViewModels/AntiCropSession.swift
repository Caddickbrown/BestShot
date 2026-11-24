import Photos
import PhotosUI
import SwiftUI

/// Anti-Crop, in place (Dan, 24 Nov): the photo opened is the one being
/// edited. Choose a band, Cut, and the band is gone and the joined photo is
/// shown, ready for the next cut. Undo and Redo step through the cuts, Revert
/// goes back to the original, and Export saves the photo as it is now.
///
/// The original is never written unless "Replace original" is chosen. Each
/// cut is a PNG in the draft folder, with `draft.json` beside it, so an app
/// switch or a crash loses nothing: opening Anti-Crop again offers to carry on.
@MainActor @Observable
final class AntiCropSession {
  /// The photo as it is now: the original, or the last cut.
  var source: AntiCropBridge.Source?
  var edit = AntiCropConfiguration()
  var error: String?
  var notice: String?
  var busy = false
  var progress = 0.0
  var phase = ""
  /// The last export, for Share.
  private(set) var exported: URL?
  /// Overwrite the original on Export (off unless chosen, each time).
  var replaceOriginal = false

  /// The original, then the photo after each cut.
  private(set) var steps: [String] = []
  /// The step shown.
  private(set) var position = 0
  /// The step last exported; nil when nothing has been.
  private(set) var savedPosition: Int? = 0
  /// What the photo is called ("IMG_1234.HEIC") and where it came from.
  private(set) var name = ""
  private(set) var photoID: String?
  /// Opened from Files: the file Replace original writes (this run only).
  private var fileURL: URL?

  let draft: AntiCropDraft
  private var workspace: MediaWorkspace?
  private var task: Task<Void, Never>?
  private var job: MediaRenderJob?

  init(draft: AntiCropDraft = AntiCropDraft.standard) {
    self.draft = draft
  }

  var stem: String { (name as NSString).deletingPathExtension }
  var cuts: Int { position }
  var canUndo: Bool { position > 0 && !busy }
  var canRedo: Bool { position < steps.count - 1 && !busy }
  var canRevert: Bool { position > 0 && !busy }
  /// Cuts made since the last export.
  var isDirty: Bool { savedPosition != position }
  /// Replace original can only write back where it came from.
  var canReplaceOriginal: Bool { photoID != nil || fileURL != nil }

  var geometry: CropGeometry? {
    guard let source else { return nil }
    return try? edit.plan(width: source.width, height: source.height)
  }
  var validation: String? {
    guard let source else { return nil }
    do {
      _ = try edit.plan(width: source.width, height: source.height)
      return nil
    } catch { return error.localizedDescription }
  }

  /// The band back in the middle third, across or down as it was.
  func reset() {
    guard let source else { return }
    let dimension = edit.axis == "horizontal" ? source.height : source.width
    edit.remove_start_px = max(1, dimension / 3)
    edit.remove_end_px = max(2, dimension * 2 / 3)
  }

  // MARK: - Opening

  /// Opens a photo to edit. `name` is what it's called; `photoID` and
  /// `fileURL` say where Replace original would write.
  func open(_ url: URL, removeAfter: Bool = false, name: String? = nil, photoID: String? = nil, fileURL: URL? = nil) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Opening image…"
    let draft = draft
    task = Task {
      defer { busy = false }
      do {
        let (file, image) = try await Task.detached(priority: .userInitiated) { () throws -> (String, AntiCropBridge.Source) in
          defer { if removeAfter { ToolPickedFile.remove(url) } }
          try draft.clear()
          let file = try draft.keep(url, as: "original")
          do {
            return (file, try AntiCropBridge.inspect(draft.url(file)))
          } catch {
            try? draft.clear()
            throw error
          }
        }.value
        try Task.checkCancellation()
        self.name = name ?? url.lastPathComponent
        self.photoID = photoID
        self.fileURL = fileURL
        steps = [file]
        position = 0
        savedPosition = 0
        exported = nil
        replaceOriginal = false
        notice = nil
        show(image)
        edit.source_ref = self.name
        reset()
        persist()
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  func openPhoto(_ item: PhotosPickerItem) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Downloading selected image…"
    task = Task {
      do {
        guard let picked = try await item.loadTransferable(type: ToolPickedFile.self) else {
          throw MediaToolError.message("Photos could not provide this image. Try exporting it to Files first.")
        }
        if Task.isCancelled {
          ToolPickedFile.remove(picked.url)
          throw CancellationError()
        }
        busy = false
        open(picked.url, removeAfter: true, photoID: item.itemIdentifier)
      } catch {
        busy = false
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  /// A draft with cuts not yet exported, from before the app was closed.
  var waitingDraft: AntiCropDraft.State? {
    guard source == nil, let state = draft.load(), state.position != state.savedPosition, state.position > 0 else { return nil }
    return state
  }

  /// Carry on where you left off.
  func resume() {
    guard let state = draft.load(), !busy else { return }
    busy = true
    let draft = draft
    task = Task {
      defer { busy = false }
      do {
        let image = try await Task.detached(priority: .userInitiated) {
          try AntiCropBridge.inspect(draft.url(state.steps[state.position]))
        }.value
        name = state.name
        photoID = state.photoID
        fileURL = nil
        steps = state.steps
        position = state.position
        savedPosition = state.savedPosition
        show(image)
        edit.source_ref = name
        reset()
        notice = "Carried on: \(position) cut\(position == 1 ? "" : "s") not yet exported."
      } catch {
        self.error = "The unsaved cuts couldn't be read. \(error.localizedDescription)"
        startFresh()
      }
    }
  }

  /// Start fresh: the unsaved cuts are dropped.
  func startFresh() {
    try? draft.clear()
    source = nil
    steps = []
    position = 0
    savedPosition = 0
    exported = nil
  }

  // MARK: - Cutting

  /// The band taken out and the rest joined, as a new step on the one
  /// shown (any steps after it are dropped, as Undo's redo is).
  func cut() {
    guard !busy, let source, geometry != nil else { return }
    let workspace: MediaWorkspace
    do { workspace = try self.workspace ?? MediaWorkspace() } catch {
      self.error = error.localizedDescription
      return
    }
    self.workspace = workspace
    let snapshot = edit
    let draft = draft
    let job = MediaRenderJob()
    self.job = job
    busy = true
    progress = 0
    phase = "Cutting…"
    error = nil
    task = Task {
      defer {
        busy = false
        self.job = nil
      }
      do {
        let worker = Task.detached(priority: .userInitiated) { () throws -> (String, AntiCropBridge.Source) in
          let made = try AntiCropBridge.export(source: source, edit: snapshot, workspace: workspace, job: job) { value in
            Task { @MainActor [weak self] in self?.progress = value }
          }
          let file = try draft.keep(made, as: "cut", move: true)
          return (file, try AntiCropBridge.inspect(draft.url(file)))
        }
        let (file, image) = try await withTaskCancellationHandler { try await worker.value } onCancel: {
          job.cancel()
          worker.cancel()
        }
        try Task.checkCancellation()
        let dropped = steps.suffix(from: position + 1)
        steps = Array(steps.prefix(position + 1)) + [file]
        if let saved = savedPosition, saved > position { savedPosition = nil }
        position += 1
        for old in dropped { draft.remove(old) }
        show(image)
        reset()
        notice = "Cut \(position) · now \(image.width) × \(image.height) px."
        persist()
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  func undo() { go(to: position - 1) }
  func redo() { go(to: position + 1) }
  /// Back to the original; Redo steps forward through the cuts again.
  func revert() { go(to: 0) }

  private func go(to step: Int) {
    guard !busy, steps.indices.contains(step), step != position else { return }
    let url = draft.url(steps[step])
    busy = true
    task = Task {
      defer { busy = false }
      do {
        let image = try await Task.detached(priority: .userInitiated) { try AntiCropBridge.inspect(url) }.value
        position = step
        show(image)
        reset()
        notice = step == 0 ? "Back to the original." : "Cut \(step) of \(steps.count - 1)."
        persist()
      } catch { self.error = error.localizedDescription }
    }
  }

  private func show(_ image: AntiCropBridge.Source) {
    source = image
  }

  // MARK: - Exporting

  /// The photo as it is now, named `<name>-anticrop.png`, ready to save or share.
  func exportFile() throws -> URL {
    guard steps.indices.contains(position) else { throw MediaToolError.message("Nothing to export.") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BestShot-anticrop-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return try WorkingCopyExport.render(draft.url(steps[position]), name: "\(stem)-anticrop", format: .png, to: folder)
  }

  /// Export: a new photo in Photos (or, with Replace original, the original
  /// itself). Then `then` runs: what was waiting on the export, if anything.
  func export(then: (() -> Void)? = nil) {
    guard !busy, source != nil else { return }
    busy = true
    phase = "Exporting…"
    error = nil
    let replace = replaceOriginal
    task = Task {
      defer { busy = false }
      do {
        let file = try exportFile()
        if replace {
          try await replaceOriginal(with: file)
          notice = "Replaced the original."
        } else {
          guard await PhotoLibraryService.shared.saveFile(file, isVideo: false) else {
            throw MediaToolError.message("Couldn't save. Allow BestShot to add to Photos in Settings.")
          }
          notice = "Exported to Photos as \(file.lastPathComponent)."
        }
        exported = file
        markExported()
        then?()
      } catch { self.error = error.localizedDescription }
    }
  }

  /// The current step counts as saved (exported here, or shared).
  func markExported() {
    savedPosition = position
    replaceOriginal = false
    persist()
  }

  private func replaceOriginal(with file: URL) async throws {
    if let photoID {
      try await AntiCropSession.replacePhoto(photoID, with: file)
    } else if let fileURL {
      let format = ToolOutputFormat.from(extension: fileURL.pathExtension)
      let folder = file.deletingLastPathComponent()
      let rendered = try WorkingCopyExport.render(file, name: "replacement", format: format, to: folder)
      let scoped = fileURL.startAccessingSecurityScopedResource()
      defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
      var coordination: NSError?
      var failure: Error?
      NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordination) { target in
        do { _ = try FileManager.default.replaceItemAt(target, withItemAt: rendered) } catch { failure = error }
      }
      if let error = coordination ?? failure { throw error }
    } else {
      throw MediaToolError.message("This photo can't be replaced from here. Export saves it as a new photo.")
    }
  }

  /// An edit on the Photos item: Photos keeps the original, and its own
  /// Revert undoes this.
  static func replacePhoto(_ id: String, with file: URL) async throws {
    let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    guard status == .authorized || status == .limited,
      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    else { throw MediaToolError.message("BestShot needs full access to Photos to replace the original.") }
    let input: PHContentEditingInput? = await withCheckedContinuation { done in
      asset.requestContentEditingInput(with: nil) { input, _ in done.resume(returning: input) }
    }
    guard let input else { throw MediaToolError.message("Photos wouldn't open this photo for editing.") }
    let output = PHContentEditingOutput(contentEditingInput: input)
    let jpeg = try WorkingCopyExport.render(file, name: "rendered", format: .jpeg, to: file.deletingLastPathComponent())
    try? FileManager.default.removeItem(at: output.renderedContentURL)
    try FileManager.default.copyItem(at: jpeg, to: output.renderedContentURL)
    output.adjustmentData = PHAdjustmentData(
      formatIdentifier: "com.caddickbrown.bestshot.anticrop", formatVersion: "1", data: Data("anticrop".utf8))
    try await PHPhotoLibrary.shared().performChanges {
      PHAssetChangeRequest(for: asset).contentEditingOutput = output
    }
  }

  func cancel() {
    job?.cancel()
    task?.cancel()
  }

  private func persist() {
    draft.save(.init(name: name, photoID: photoID, steps: steps, position: position, savedPosition: savedPosition))
  }
}

extension ToolOutputFormat {
  /// The format a file's extension names; JPEG when it's none of these.
  static func from(extension ext: String) -> ToolOutputFormat {
    switch ext.lowercased() {
    case "png": return .png
    case "heic", "heif": return .heic
    case "tif", "tiff": return .tiff
    default: return .jpeg
    }
  }
}

/// Where Anti-Crop keeps the photo being edited: the original and each
/// cut, with the state beside them. Application Support, left out of backups.
final class AntiCropDraft: @unchecked Sendable {
  struct State: Codable, Equatable {
    var name: String
    var photoID: String?
    var steps: [String]
    var position: Int
    var savedPosition: Int?
  }

  static let standard: AntiCropDraft = {
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      return AntiCropDraft(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("BestShot-anticrop-tests-\(UUID().uuidString)", isDirectory: true))
    }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return AntiCropDraft(directory: base.appendingPathComponent("Anti-Crop Draft", isDirectory: true))
  }()

  let directory: URL
  private var stateURL: URL { directory.appendingPathComponent("draft.json") }

  init(directory: URL) {
    self.directory = directory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var url = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
  }

  func url(_ file: String) -> URL { directory.appendingPathComponent(file) }

  /// A file into the draft under a new name. Copied (the original is only
  /// read) unless `move`.
  func keep(_ url: URL, as prefix: String, move: Bool = false) throws -> String {
    let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
    let file = "\(prefix)-\(UUID().uuidString).\(ext)"
    if move {
      try FileManager.default.moveItem(at: url, to: self.url(file))
    } else {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      var coordination: NSError?
      var failure: Error?
      NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { readable in
        do { try FileManager.default.copyItem(at: readable, to: self.url(file)) } catch { failure = error }
      }
      if let error = coordination ?? failure { throw error }
    }
    return file
  }
  func remove(_ file: String) { try? FileManager.default.removeItem(at: url(file)) }

  func save(_ state: State) {
    guard let data = try? JSONEncoder().encode(state) else { return }
    try? data.write(to: stateURL, options: .atomic)
  }
  func load() -> State? {
    guard let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(State.self, from: data),
      !state.steps.isEmpty, state.steps.indices.contains(state.position),
      state.steps.allSatisfy({ FileManager.default.fileExists(atPath: url($0).path) })
    else { return nil }
    return state
  }
  /// Everything in the draft gone.
  func clear() throws {
    for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
      try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }
}
