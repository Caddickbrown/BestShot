import CoreGraphics
import Foundation
import SwiftUI

/// The tray of working copies every photo tool shares: what Make and Glue
/// put there, what can go into another tool, and what Save sends to Photos
/// or a folder. One tray for the app, on disk in `WorkingCopyStore`.
@MainActor @Observable
final class WorkingCopies {
  static let shared = WorkingCopies(store: WorkingCopies.makeStore())

  /// A copy (or several) sent to a tool: the tool picks it up when it opens.
  struct Request: Equatable {
    let id = UUID()
    let tool: WorkingTool
    let copies: [UUID]
    /// Multi Crop: open the copy's original (with its cut sections), not the copy.
    var original = false
  }

  enum SaveTarget {
    /// iPhone and iPad.
    case photos
    /// A folder: Folders' own (beside the photos), or one chosen on the Mac.
    case folder(URL)
  }

  private(set) var copies: [WorkingCopy] = []
  /// Tapped in the tray. Save and Discard act on these, or on all when none are.
  var selection: Set<UUID> = []
  private(set) var thumbnails: [String: CGImage] = [:]
  private(set) var bytes: Int64 = 0
  var notice: String?
  private(set) var saving = false
  /// The tray strip open or folded down to its one line. Remembered.
  var expanded = UserDefaults.standard.object(forKey: "tools.tray.expanded") as? Bool ?? true {
    didSet { UserDefaults.standard.set(expanded, forKey: "tools.tray.expanded") }
  }
  var pending: Request?
  /// Discards Undo can bring back, newest last.
  private(set) var discards: [[WorkingCopyStore.Removed]] = []
  static let undoLimit = 20

  private let store: WorkingCopyStore?
  private var loading: Set<String> = []

  init(store: WorkingCopyStore?) {
    self.store = store
    if let store {
      let cleared = store.purge()
      if cleared > 0 { notice = "Cleared \(cleared) working cop\(cleared == 1 ? "y" : "ies") older than 7 days." }
      try? store.persist()
    }
    refresh()
  }

  nonisolated static func makeStore() -> WorkingCopyStore? {
    // The tests run inside the app: never touch the real tray.
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      return try? WorkingCopyStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("BestShot-tray-tests-\(UUID().uuidString)", isDirectory: true))
    }
    return try? WorkingCopyStore(directory: WorkingCopyStore.defaultDirectory())
  }

  var directory: URL? { store?.directory }
  var isEmpty: Bool { copies.isEmpty }
  func copy(_ id: UUID) -> WorkingCopy? { copies.first { $0.id == id } }
  func url(_ copy: WorkingCopy) -> URL? { store?.url(copy.step.file) }
  func thumbnail(_ copy: WorkingCopy) -> CGImage? { thumbnails[copy.step.file] }
  /// The selection in tray order, or every copy when nothing is selected.
  var chosen: [WorkingCopy] {
    let picked = copies.filter { selection.contains($0.id) }
    return picked.isEmpty ? copies : picked
  }
  /// The one copy selected, for its history.
  var single: WorkingCopy? { selection.count == 1 ? copies.first { selection.contains($0.id) } : nil }
  var canUndoDiscard: Bool { !discards.isEmpty }
  /// "4 working copies · 23 MB on this iPhone".
  var summary: String {
    let n = copies.count
    let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    return "\(n) working cop\(n == 1 ? "y" : "ies") · \(size)"
  }

  func toggle(_ id: UUID) {
    if selection.remove(id) == nil { selection.insert(id) }
  }

  // MARK: - Adding what a tool made

  /// Files a tool made (taken into the store), each a copy whose history is
  /// `lineage` plus its own step. With `replacing`, the first file is a new
  /// step on that copy (cropping a copy again) and the rest go in after it.
  /// Returns the copies' ids, in the files' order.
  @discardableResult
  func add(made files: [(url: URL, name: String)], tool: WorkingTool, lineage: [WorkingStep], format: ToolOutputFormat,
           keywords: [String], folder: URL?, replacing: UUID? = nil) -> [UUID] {
    guard let store else {
      notice = "Working copies can't be kept on this device."
      return []
    }
    var steps: [WorkingStep] = []
    for made in files {
      do {
        let stored = try WorkingCopyStore.importFile(made.url, into: store.directory, move: true)
        steps.append(WorkingStep(file: stored.file, tool: tool, name: made.name, width: stored.width, height: stored.height, made: Date()))
      } catch {
        notice = "Couldn't keep a working copy: \(error.localizedDescription)"
      }
    }
    guard !steps.isEmpty else { return [] }
    var ids: [UUID] = []
    var rest = steps[...]
    var insertAt: Int?
    if let replacing, let old = store.copy(replacing), let first = rest.popFirst() {
      // On the version that was opened, even if the tray has stepped it since.
      let parent = lineage.isEmpty ? old.lineage : lineage
      let copy = WorkingCopy(id: old.id, steps: parent + [first], format: format, keywords: old.keywords, folder: old.folder)
      store.replace(copy)
      ids.append(copy.id)
      insertAt = (store.index(of: copy.id) ?? store.copies.count - 1) + 1
      let siblings = rest.map { WorkingCopy(steps: parent + [$0], format: format, keywords: keywords, folder: copy.folder) }
      store.insert(siblings, at: insertAt)
      ids += siblings.map(\.id)
    } else {
      let new = rest.map { WorkingCopy(steps: lineage + [$0], format: format, keywords: keywords, folder: folder?.path) }
      store.insert(new)
      ids += new.map(\.id)
    }
    selection = []
    commit()
    return ids
  }

  /// The photo a tool opened, kept as the first step of what's made from it.
  /// Copied, never moved: the source is only read. Runs off the main actor.
  nonisolated static func keepOriginal(_ url: URL, name: String, in directory: URL) throws -> WorkingStep {
    let stored = try WorkingCopyStore.importFile(url, into: directory, move: false)
    return WorkingStep(file: stored.file, tool: .original, name: name, width: stored.width, height: stored.height, made: Date())
  }

  // MARK: - History

  func stepBack(_ id: UUID) { edit(id) { $0.stepBack() } }
  func stepForward(_ id: UUID) { edit(id) { $0.stepForward() } }
  func startAgain(_ id: UUID) { edit(id) { $0.startAgain() } }
  func move(_ id: UUID, by delta: Int) {
    store?.move(id, by: delta)
    commit()
  }

  private func edit(_ id: UUID, _ body: (inout WorkingCopy) -> Void) {
    guard let store, var copy = store.copy(id) else { return }
    body(&copy)
    store.replace(copy)
    commit()
  }

  // MARK: - Multi Crop's progress on a scan

  func progress(for key: String) -> [TakenSection] { store?.progress[key]?.taken ?? [] }
  func setProgress(_ taken: [TakenSection], for key: String) {
    guard let store else { return }
    store.progress[key] = taken.isEmpty ? nil : .init(taken: taken, updated: Date())
    try? store.persist()
  }
  /// A copy put back as it was (a cut on it undone).
  func revert(_ copy: WorkingCopy) {
    guard let store else { return }
    let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? [])
    var copy = copy
    guard copy.keepOnly(existing: existing) else { return }
    if store.index(of: copy.id) == nil { store.insert([copy]) } else { store.replace(copy) }
    commit()
  }

  // MARK: - Discard and its Undo

  /// Takes copies out of the tray. Undo brings them back; their files stay
  /// until the Undo is too far back, or the app next starts.
  func discard(_ ids: Set<UUID>) {
    guard let store, !ids.isEmpty else { return }
    let removed = store.remove(ids)
    guard !removed.isEmpty else { return }
    discards.append(removed)
    if discards.count > Self.undoLimit { discards.removeFirst() }
    selection.subtract(ids)
    notice = "Discarded \(removed.count) working cop\(removed.count == 1 ? "y" : "ies")."
    commit()
  }
  func undoDiscard() {
    guard let store, let last = discards.popLast() else { return }
    store.restore(last)
    notice = "Brought back \(last.count)."
    commit()
  }

  // MARK: - Saving

  /// Writes the copies out in tray order (Renumber's order, for Multi Crop)
  /// and takes them out of the tray once they're safely saved. Returns the
  /// files saved in a folder (none for Photos).
  @discardableResult
  func save(_ ids: [UUID], to target: SaveTarget) async -> [URL] {
    guard let store, !saving else { return [] }
    let chosen = copies.filter { ids.contains($0.id) }
    guard !chosen.isEmpty else { return [] }
    saving = true
    defer { saving = false }
    let jobs = chosen.map { (id: $0.id, url: store.url($0.step.file), name: $0.name, format: $0.format, folder: $0.folder) }
    let outbox = FileManager.default.temporaryDirectory.appendingPathComponent("BestShot-save-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: outbox) }
    var done: Set<UUID> = []
    var published: [URL] = []
    var problem: String?
    for job in jobs {
      do {
        let file = try await Task.detached(priority: .userInitiated) { () throws -> URL in
          let dir = outbox.appendingPathComponent(job.id.uuidString, isDirectory: true)
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          return try WorkingCopyExport.render(job.url, name: job.name, format: job.format, to: dir)
        }.value
        switch target {
        case .photos:
          guard await PhotoLibraryService.shared.saveFile(file, isVideo: false) else {
            problem = "Couldn't save. Allow BestShot to add to Photos in Settings."
            break
          }
          done.insert(job.id)
        case .folder(let folder):
          let scoped = folder.startAccessingSecurityScopedResource()
          defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
          let into = Self.destination(for: job.folder, in: folder)
          let name = WorkingCopyExport.uniqueName(job.name, ext: file.pathExtension, taken: ToolImaging.names(in: into))
          published.append(try ToolImaging.publish(file, as: name, in: into))
          done.insert(job.id)
        }
      } catch {
        problem = error.localizedDescription
      }
      if problem != nil { break }
    }
    finish(saved: done)
    let place: String = {
      switch target {
      case .photos: return "Photos"
      case .folder(let url): return url.lastPathComponent
      }
    }()
    notice = problem.map { done.isEmpty ? $0 : "Saved \(done.count) of \(jobs.count). \($0)" }
      ?? "Saved \(done.count) to \(place)."
    return published
  }

  /// Beside its own photo when that's inside `folder` (Folders, with
  /// subfolders), else in `folder` itself.
  nonisolated static func destination(for own: String?, in folder: URL) -> URL {
    guard let own else { return folder }
    let base = folder.standardizedFileURL.path
    let path = URL(fileURLWithPath: own).standardizedFileURL.path
    return path == base || path.hasPrefix(base + "/") ? URL(fileURLWithPath: path, isDirectory: true) : folder
  }

  /// Files ready to hand over (Save to Files on iPhone and iPad), in a folder
  /// of their own the caller removes. `finish` then takes the copies out.
  func prepare(_ ids: [UUID]) async throws -> (folder: URL, files: [URL]) {
    guard let store else { throw MediaToolError.message("Working copies can't be kept on this device.") }
    let jobs = copies.filter { ids.contains($0.id) }.map { (url: store.url($0.step.file), name: $0.name, format: $0.format) }
    let outbox = FileManager.default.temporaryDirectory.appendingPathComponent("BestShot-save-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    let files = try await Task.detached(priority: .userInitiated) { () throws -> [URL] in
      var taken: [String] = []
      return try jobs.map { job in
        let name = WorkingCopyExport.uniqueName(job.name, ext: job.format.ext, taken: taken)
        taken.append(name)
        return try WorkingCopyExport.render(job.url, name: (name as NSString).deletingPathExtension, format: job.format, to: outbox)
      }
    }.value
    return (outbox, files)
  }

  /// Saved copies leave the tray, and their files go once nothing needs them.
  func finish(saved ids: Set<UUID>) {
    guard let store, !ids.isEmpty else { return }
    store.remove(ids)
    selection.subtract(ids)
    commit()
  }

  // MARK: - Sending to a tool

  func send(_ ids: [UUID], to tool: WorkingTool, original: Bool = false) {
    let kept = copies.filter { ids.contains($0.id) }.map(\.id)
    guard !kept.isEmpty else { return }
    pending = Request(tool: tool, copies: kept, original: original)
  }
  /// The copies waiting for `tool`, once: the tool takes them as it opens.
  func take(for tool: WorkingTool) -> [WorkingCopy] {
    guard let pending, pending.tool == tool else { return [] }
    self.pending = nil
    return pending.copies.compactMap(copy)
  }

  // MARK: - Keeping it all in step

  private func commit() {
    guard let store else { return }
    store.held = Set(discards.flatMap { $0.flatMap { Array($0.copy.files) } })
    do { try store.persist() } catch { notice = "Couldn't write the tray: \(error.localizedDescription)" }
    store.collectGarbage()
    refresh()
  }

  private func refresh() {
    copies = store?.copies ?? []
    selection = selection.filter { id in copies.contains { $0.id == id } }
    let live = Set(copies.map(\.step.file))
    thumbnails = thumbnails.filter { live.contains($0.key) }
    bytes = store?.bytesUsed() ?? 0
    guard let store else { return }
    for file in live where thumbnails[file] == nil && !loading.contains(file) {
      loading.insert(file)
      let url = store.url(file)
      Task {
        let image = await Task.detached(priority: .utility) { WorkingCopyExport.thumbnail(url) }.value
        self.loading.remove(file)
        if let image, self.copies.contains(where: { $0.step.file == file }) { self.thumbnails[file] = image }
      }
    }
  }
}

extension WorkingCopy {
  /// What a tool calls it when it opens it: its name, so what's made from
  /// "IMG_1-2" is "IMG_1-2-1". Only the name is used; the file is read from the store.
  static func origin(_ copy: WorkingCopy) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(copy.name).png")
  }
}

/// Opens a tool from the tray (another tool than the one showing). Set by the
/// screens that can switch tools: the main menu, and Folders' sheet.
struct OpenToolAction {
  let run: (WorkingTool) -> Void
  func callAsFunction(_ tool: WorkingTool) { run(tool) }
}

private struct OpenToolKey: EnvironmentKey {
  static let defaultValue: OpenToolAction? = nil
}

extension EnvironmentValues {
  var openTool: OpenToolAction? {
    get { self[OpenToolKey.self] }
    set { self[OpenToolKey.self] = newValue }
  }
}
