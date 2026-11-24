import PhotosUI
import SwiftUI

/// Multi Crop's editor state: one source, its boxes, and the files made from
/// them. In Folders (`beside` set) the files go next to the source; elsewhere
/// they wait in the workspace for Save to Photos or Share.
@MainActor @Observable
final class MultiCropSession {
  struct Edit: Equatable {
    var boxes: [CropBoxModel] = []
    var trim = 0
    /// Boxes left out of what's made (tapped off in the strip, or Space).
    var off: Set<String> = []
    /// The output order picked with `#`; empty is reading order.
    var order: [String] = []
    /// Sections already cut out into working copies, marked on the source
    /// and left out of Find. Part of the edit, so ⌘Z puts a cut back.
    var taken: [TakenSection] = []
  }

  var source: ToolImage?
  var edit = Edit() {
    didSet { if oldValue.taken != edit.taken { saveProgress() } }
  }
  /// Who this source is, for its progress kept with the working copies:
  /// name, size and bytes, so the same scan opened again is recognised.
  private(set) var progressKey: String?
  var focused: String?
  var format = ToolOutputFormat.saved("multicrop") { didSet { format.save("multicrop") } }
  var results: [URL] = []
  var error: String?
  var notice: String?
  var busy = false
  var progress = 0.0
  var phase = ""
  /// Folders: the directory new files are published into.
  var beside: URL?
  /// Folders: told about the files once they're beside the source.
  var onMade: (([URL], String) -> Void)?
  /// Leaves the editor (Folders' sheet); nil where it's a place of its own.
  var onClose: (() -> Void)?
  /// The canvas zoom (1 fits), shared by the keys, the phone and the monitor.
  var zoom: CGFloat = 1
  /// `#` is on: the boxes picked so far, in their new order.
  var renumbering: [String]?
  /// The output strip under the canvas (`v`). Remembered between launches.
  var showStrip = UserDefaults.standard.object(forKey: "tools.multicrop.strip") as? Bool ?? true {
    didSet { UserDefaults.standard.set(showStrip, forKey: "tools.multicrop.strip") }
  }
  /// Each box as it will be saved, at preview size, by box id.
  private(set) var thumbnails: [String: CGImage] = [:]
  private var thumbnailTask: Task<Void, Never>?

  private(set) var history = EditHistory<Edit>()
  private var workspace: MediaWorkspace?
  private var task: Task<Void, Never>?
  private var job: MediaRenderJob?
  private var nextID = 1
  /// Whether the boxes are still exactly what Find made (Find may replace them).
  private var untouchedFind = false

  /// The source when it's a working copy: its id and the steps up to the
  /// version opened, so what's made from it carries that history on.
  private(set) var sourceCopy: UUID?
  private var sourceLineage: [WorkingStep] = []
  /// The original, once kept as the first step of what's made from it.
  private var originalStep: WorkingStep?

  /// The previous image's boxes, in proportion, for Use last crop. Kept until the app quits.
  static var lastCrop: (boxes: [CropBoxModel], trim: Int)?

  /// The boxes that will be made.
  var included: [CropBoxModel] { edit.boxes.filter { !edit.off.contains($0.id) } }
  func isOff(_ id: String) -> Bool { edit.off.contains(id) }
  /// The picked order over the boxes being made; boxes added since go on the end.
  var effectiveOrder: [String] {
    guard !edit.order.isEmpty else { return [] }
    let ids = included.map(\.id)
    let kept = edit.order.filter { ids.contains($0) }
    return kept + ids.filter { !kept.contains($0) }
  }

  /// The number the next cut gets: after the ones already taken.
  var nextNumber: Int { (edit.taken.map(\.number).max() ?? 0) + 1 }
  /// The box ↵ cuts: the one selected, else the first suggestion.
  var nextCut: CropBoxModel? { box(focused) ?? orderedIDs.first.flatMap(box) }

  var plan: MultiCropPlan? {
    guard let source, !included.isEmpty else { return nil }
    return try? MultiCropBridge.plan(source: source, boxes: included, trim: edit.trim, order: effectiveOrder, start: nextNumber)
  }
  var validation: String? {
    guard let source, !included.isEmpty else { return nil }
    do {
      _ = try MultiCropBridge.plan(source: source, boxes: included, trim: edit.trim, order: effectiveOrder, start: nextNumber)
      return nil
    } catch { return error.localizedDescription }
  }
  /// Box numbers in output (reading) order.
  var numbers: [String: Int] {
    // Numbered on from the sections already cut, as they'll be named.
    Dictionary(uniqueKeysWithValues: (plan?.boxes ?? []).map { ($0.id, $0.number + nextNumber - 1) })
  }
  var canUseLast: Bool { Self.lastCrop != nil && source != nil }

  // MARK: - Changes, each one step of Undo

  func change(_ body: (inout Edit) -> Void) {
    let old = edit
    body(&edit)
    history.record(old, now: edit)
    if old != edit {
      results = []
      untouchedFind = false
      refreshThumbnails()
    }
  }
  func beginDrag() { history.begin(edit) }
  func endDrag() {
    history.end(edit)
    untouchedFind = false
    results = []
    refreshThumbnails()
  }
  func undo() {
    guard let e = history.undo(edit) else { return }
    let before = edit.taken
    edit = e
    keepFocus()
    refreshThumbnails()
    // A cut undone: the section is back on the source and its copy leaves the tray.
    let undone = before.filter { t in !e.taken.contains { $0.id == t.id } }
    guard !undone.isEmpty else { return }
    let tray = WorkingCopies.shared
    for t in undone {
      if let restores = t.restores {
        tray.revert(restores)
        sourceCopy = restores.id
      } else if let id = t.copy {
        tray.finish(saved: [id])
      }
    }
    // What was cut can't be redone: its copy is gone.
    history.dropRedo()
    focused = undone.last.flatMap { t in edit.boxes.contains { $0.id == t.box.id } ? t.box.id : nil } ?? focused
    notice = undone.count == 1 ? "Cut \(undone[0].number) put back." : "\(undone.count) cuts put back."
  }
  func redo() { if let e = history.redo(edit) { edit = e; keepFocus(); refreshThumbnails() } }

  // MARK: - Cutting out, one section at a time

  /// ↵: the selected box (or the first suggestion) cut out into a working copy.
  func cutSelected() {
    guard let box = nextCut else { return }
    focused = box.id
    cut([box.id])
  }
  /// ⇧↵: every remaining box at once.
  func cutAll() { cut(nil) }

  /// A cut section tapped on the source: its copy, selected in the tray.
  func showCut(_ section: TakenSection) {
    let tray = WorkingCopies.shared
    if let id = section.copy, let copy = tray.copy(id) {
      tray.selection = [id]
      tray.expanded = true
      notice = "Cut \(section.number) is \(copy.name), selected in the working copies."
    } else {
      notice = "Cut \(section.number) has been saved or discarded."
    }
  }
  func takenHit(_ p: CGPoint) -> TakenSection? {
    edit.taken.reversed().first { Self.inside(p, $0.box.quad) }
  }

  /// Start again: the cut marks cleared (the copies stay in the tray) and Find run afresh.
  func startAgain() {
    guard !edit.taken.isEmpty else { return }
    change { $0.taken = [] }
    notice = "Cut marks cleared. The working copies are still in the tray."
    find(replacing: true)
  }

  /// Find's boxes, less any that cover a section already cut out.
  static func untaken(_ found: [CropBoxModel], taken: [TakenSection]) -> [CropBoxModel] {
    found.filter { b in !taken.contains { overlapping($0.box.bounds, b.bounds) } }
  }
  static func overlapping(_ a: CGRect, _ b: CGRect) -> Bool {
    let i = a.intersection(b)
    guard !i.isNull else { return false }
    return i.width * i.height > 0.5 * min(a.width * a.height, b.width * b.height)
  }
  static func inside(_ p: CGPoint, _ q: [CGPoint]) -> Bool {
    var sign: CGFloat = 0
    for i in 0..<q.count {
      let (a, b) = (q[i], q[(i + 1) % q.count])
      let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
      if cross != 0 {
        if sign == 0 { sign = cross > 0 ? 1 : -1 } else if (cross > 0) != (sign > 0) { return false }
      }
    }
    return true
  }
  /// "Sheet.png|2400x1800|5123456".
  nonisolated static func progressKey(stem: String, width: Int, height: Int, bytes: Int) -> String {
    "\(stem)|\(width)x\(height)|\(bytes)"
  }
  private func saveProgress() {
    guard let progressKey else { return }
    WorkingCopies.shared.setProgress(edit.taken, for: progressKey)
  }

  // MARK: - Leaving out and renumbering

  /// Leave a box out of what's made, or put it back (one step of Undo).
  func toggleOff(_ id: String? = nil) {
    guard let id = id ?? focused, box(id) != nil else { return }
    change { e in
      if e.off.remove(id) == nil { e.off.insert(id) }
    }
  }
  /// `#`: the boxes are then picked in their new order.
  func startRenumber() {
    guard included.count > 1 else { return }
    renumbering = []
    focused = nil
  }
  /// One box picked while renumbering; the last one ends it.
  func pick(_ id: String) {
    guard var picked = renumbering, included.contains(where: { $0.id == id }), !picked.contains(id) else { return }
    picked.append(id)
    renumbering = picked
    if picked.count == included.count { endRenumber() }
  }
  /// Ends renumbering: what was picked comes first, the rest keep their order.
  func endRenumber() {
    guard let picked = renumbering else { return }
    renumbering = nil
    guard !picked.isEmpty else { return }
    let current = orderedIDs.filter { !edit.off.contains($0) }
    let order = picked + current.filter { !picked.contains($0) }
    if order != current { change { $0.order = order } }
  }

  // MARK: - The output strip

  /// Re-cuts the strip's thumbnails a moment after the last change.
  func refreshThumbnails() {
    thumbnailTask?.cancel()
    guard let source, !edit.boxes.isEmpty else {
      thumbnails = [:]
      return
    }
    let boxes = edit.boxes
    let trim = edit.trim
    thumbnailTask = Task {
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      guard let workspace = try? self.workspace ?? MediaWorkspace() else { return }
      self.workspace = workspace
      let made = await Task.detached(priority: .utility) {
        MultiCropBridge.thumbnails(source: source, boxes: boxes, trim: trim, workspace: workspace)
      }.value
      guard !Task.isCancelled else { return }
      self.thumbnails = made
    }
  }
  private func keepFocus() { if let f = focused, !edit.boxes.contains(where: { $0.id == f }) { focused = nil } }

  func newID() -> String {
    while edit.boxes.contains(where: { $0.id == "b\(nextID)" }) { nextID += 1 }
    defer { nextID += 1 }
    return "b\(nextID)"
  }

  func box(_ id: String?) -> CropBoxModel? { edit.boxes.first { $0.id == id } }
  func update(_ id: String, _ body: (inout CropBoxModel) -> Void) {
    guard let i = edit.boxes.firstIndex(where: { $0.id == id }) else { return }
    body(&edit.boxes[i])
  }

  func add() {
    guard let source else { return }
    let last = box(focused) ?? edit.boxes.last
    let (w, h) = (last?.w ?? Double(source.width) / 3, last?.h ?? Double(source.height) / 3)
    let id = newID()
    change { $0.boxes.append(.rect(id: id, CGRect(x: Double(source.width) / 2 - w / 2, y: Double(source.height) / 2 - h / 2, width: w, height: h))) }
    focused = id
  }
  func duplicate() {
    guard let source, let b = box(focused) else { return }
    var copy = b
    copy.id = newID()
    // The next free spot along the row: one box width on, or down a row at the edge.
    let bounds = b.bounds
    var d = CGVector(dx: bounds.width + 8, dy: 0)
    if bounds.maxX + d.dx > CGFloat(source.width) { d = CGVector(dx: 0, dy: bounds.height + 8) }
    copy.move(by: d)
    change { $0.boxes.append(copy) }
    focused = copy.id
  }
  func remove() {
    guard let id = focused else { return }
    let order = orderedIDs
    change { e in
      e.boxes.removeAll { $0.id == id }
      e.off.remove(id)
      e.order.removeAll { $0 == id }
    }
    if let i = order.firstIndex(of: id) {
      let rest = order.filter { $0 != id }
      focused = rest.isEmpty ? nil : rest[min(i, rest.count - 1)]
    }
  }
  /// Box ids in output order; boxes left out come after, in the order they were made.
  var orderedIDs: [String] {
    let n = numbers
    let ids = edit.boxes.map(\.id)
    return ids.sorted { a, b in
      let (na, nb) = (n[a] ?? Int.max, n[b] ?? Int.max)
      return na != nb ? na < nb : ids.firstIndex(of: a)! < ids.firstIndex(of: b)!
    }
  }
  func focusStep(_ delta: Int) {
    let ids = orderedIDs
    guard !ids.isEmpty else { return }
    guard let f = focused, let i = ids.firstIndex(of: f) else {
      focused = delta > 0 ? ids.first : ids.last
      return
    }
    focused = ids[(i + delta + ids.count) % ids.count]
  }
  func turn(_ degrees: Int, box id: String? = nil) {
    guard let id = id ?? focused ?? (edit.boxes.count == 1 ? edit.boxes.first?.id : nil) else { return }
    change { e in
      if let i = e.boxes.firstIndex(where: { $0.id == id }) { e.boxes[i].turn = ((e.boxes[i].turn + degrees) % 360 + 360) % 360 }
    }
  }
  func rotate(_ degrees: Double) {
    guard let id = focused else { return }
    change { e in
      guard let i = e.boxes.firstIndex(where: { $0.id == id }) else { return }
      if !e.boxes[i].rect { e.boxes[i].toggleCorners() }
      e.boxes[i].angle = ((e.boxes[i].angle + degrees) * 10).rounded() / 10
    }
  }
  func nudge(dx: Double, dy: Double) {
    guard let id = focused else { return }
    change { e in if let i = e.boxes.firstIndex(where: { $0.id == id }) { e.boxes[i].move(by: CGVector(dx: dx, dy: dy)) } }
  }
  func resize(dw: Double, dh: Double) {
    guard let id = focused else { return }
    change { e in
      guard let i = e.boxes.firstIndex(where: { $0.id == id }) else { return }
      if !e.boxes[i].rect { e.boxes[i].toggleCorners() }
      // From the bottom-right edge: the top-left corner stays.
      let b = e.boxes[i]
      let a = b.angle * .pi / 180
      let nw = max(16, b.w + dw), nh = max(16, b.h + dh)
      let (gw, gh) = ((nw - b.w) / 2, (nh - b.h) / 2)
      e.boxes[i].w = nw
      e.boxes[i].h = nh
      e.boxes[i].cx += gw * cos(a) - gh * sin(a)
      e.boxes[i].cy += gw * sin(a) + gh * cos(a)
    }
  }
  func toggleCorners() {
    guard let id = focused else { return }
    change { e in if let i = e.boxes.firstIndex(where: { $0.id == id }) { e.boxes[i].toggleCorners() } }
  }

  /// The previous image's boxes on this one, in proportion.
  func useLast() {
    guard let source, let last = Self.lastCrop else { return }
    change { e in
      e.boxes = last.boxes.map { $0.scaled(sx: Double(source.width), sy: Double(source.height)) }
      e.trim = last.trim
      e.off = []
      e.order = []
    }
    nextID = last.boxes.count + 1
    focused = nil
  }

  // MARK: - Keys

  /// One editor command, from the keyboard on the phone, the Mac or the monitor.
  /// False when it does nothing here (Esc with nothing to close).
  @discardableResult
  func perform(_ command: MultiCropCommand) -> Bool {
    if renumbering != nil {
      switch command {
      case .escape, .renumber, .make, .cutAll, .makeAndSave:
        endRenumber()
        return true
      case .next, .previous, .zoom, .toggleStrip: break
      default: return true
      }
    }
    switch command {
    case .find: find()
    case .add: add()
    case .duplicate: duplicate()
    case .next: focusStep(1)
    case .previous: focusStep(-1)
    case .move(let dx, let dy): nudge(dx: dx, dy: dy)
    case .resize(let dw, let dh): resize(dw: dw, dh: dh)
    case .rotate(let d): rotate(d)
    case .turn(let d): turn(d)
    case .toggleCorners: toggleCorners()
    case .remove: remove()
    case .useLast: useLast()
    case .make: make()
    case .cutAll: cutAll()
    case .makeAndSave: make(save: true)
    case .undo: undo()
    case .redo: redo()
    case .zoom(let z): zoom = ZoomCanvas<EmptyView>.step(zoom, z)
    case .renumber: startRenumber()
    case .toggleStrip: showStrip.toggle()
    case .toggleOff: toggleOff()
    case .escape:
      if focused != nil {
        focused = nil
      } else if let onClose {
        onClose()
      } else {
        return false
      }
    }
    return true
  }

  // MARK: - Opening and finding

  /// A working copy as the source: cropping it again makes its next step.
  func openCopy(_ copy: WorkingCopy) {
    guard let url = WorkingCopies.shared.url(copy) else { return }
    open(url, origin: WorkingCopy.origin(copy), extraKeywords: copy.keywords, copy: copy)
  }
  /// The original a copy was cut from, with its cut sections still marked.
  func openOriginal(of copy: WorkingCopy) {
    let first = copy.steps[0]
    guard first.tool == .original, let dir = WorkingCopies.shared.directory else { return openCopy(copy) }
    let url = dir.appendingPathComponent(first.file)
    let origin = FileManager.default.temporaryDirectory.appendingPathComponent("\(first.name).\(url.pathExtension)")
    open(url, origin: origin, extraKeywords: copy.keywords, original: first)
  }

  func open(_ url: URL, origin: URL? = nil, extraKeywords: [String] = [], removeAfter: Bool = false, stageCopy: Bool = true,
            copy: WorkingCopy? = nil, original: WorkingStep? = nil) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Opening image…"
    task = Task {
      // Busy until Find, which opening runs straight after, has started.
      var finding = false
      defer { if !finding { busy = false } }
      do {
        let workspace = try self.workspace ?? MediaWorkspace()
        self.workspace = workspace
        let image = try await Task.detached(priority: .userInitiated) {
          defer { if removeAfter { ToolPickedFile.remove(url) } }
          let readable = stageCopy ? try workspace.stage(url) : url
          let image = try ToolImaging.inspect(readable, origin: origin ?? url, extraKeywords: extraKeywords)
          let bytes = (try? readable.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
          return (image, MultiCropSession.progressKey(stem: image.stem, width: image.width, height: image.height, bytes: bytes))
        }.value
        try Task.checkCancellation()
        source = image.0
        sourceCopy = copy?.id
        sourceLineage = copy?.lineage ?? []
        originalStep = original
        progressKey = nil
        edit = Edit()
        edit.taken = WorkingCopies.shared.progress(for: image.1)
        progressKey = image.1
        thumbnails = [:]
        renumbering = nil
        history.clear()
        results = []
        focused = nil
        nextID = 1
        busy = false
        finding = true
        find(replacing: true)
        if !edit.taken.isEmpty { notice = "\(edit.taken.count) section\(edit.taken.count == 1 ? "" : "s") already cut from this scan." }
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
        busy = false
        open(picked.url, removeAfter: true)
      } catch {
        busy = false
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  /// Find photos. Replaces the boxes when none have been edited since the
  /// last Find; otherwise adds only the ones not already covered.
  func find(replacing: Bool = false) {
    guard let source, !busy else { return }
    busy = true
    phase = "Finding photos…"
    let replace = replacing || edit.boxes.isEmpty || untouchedFind
    task = Task {
      defer { busy = false }
      do {
        let all = try await Task.detached(priority: .userInitiated) { try MultiCropBridge.find(in: source) }.value
        // What's left of the scan: sections already cut out aren't suggested again.
        let found = Self.untaken(all, taken: edit.taken)
        let old = edit
        if replace {
          edit.boxes = found
          edit.off = []
          edit.order = []
          nextID = found.count + 1
        } else {
          for var b in found where !edit.boxes.contains(where: { overlaps($0.bounds, b.bounds) }) {
            b.id = newID()
            edit.boxes.append(b)
          }
        }
        if edit.trim == 0 && !found.isEmpty { edit.trim = 4 }
        history.record(old, now: edit)
        untouchedFind = true
        results = []
        refreshThumbnails()
        if focused == nil || box(focused) == nil { focused = orderedIDs.first }
        if found.isEmpty {
          notice = !all.isEmpty ? "Everything found has been cut out. Draw a box for anything left."
            : "No photos found. Drag to draw a box, or press F to try again."
        } else if notice?.hasPrefix("No photos") == true || notice?.hasPrefix("Everything") == true {
          notice = nil
        }
      } catch { self.error = error.localizedDescription }
    }
  }

  private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
    let i = a.intersection(b)
    guard !i.isNull else { return false }
    return i.width * i.height > 0.5 * min(a.width * a.height, b.width * b.height)
  }

  // MARK: - Making the files

  /// ↵: the selected section cut out into a working copy (`cutSelected`).
  /// With `save`, the one step of before: every box made into files to save
  /// or share (in Folders, written beside the source), no working copies.
  func make(save: Bool = false) {
    guard save else { return cutSelected() }
    guard !busy, let source, let workspace, plan != nil else { return }
    endRenumber()
    let snapshot = edit
    let made = included
    let order = effectiveOrder
    let format = format
    let beside = beside
    let existing = beside.map(ToolImaging.names(in:)) ?? []
    let job = MediaRenderJob()
    self.job = job
    busy = true
    progress = 0
    phase = "Making \(made.count) photo\(made.count == 1 ? "" : "s")…"
    error = nil
    results = []
    task = Task {
      defer {
        busy = false
        self.job = nil
      }
      do {
        let worker = Task.detached(priority: .userInitiated) { () throws -> [URL] in
          let made = try MultiCropBridge.export(
            source: source, boxes: made, trim: snapshot.trim, order: order, format: format, existing: existing,
            workspace: workspace, job: job
          ) { value in Task { @MainActor [weak self] in self?.progress = value } }
          guard let beside else { return made }
          var published: [URL] = []
          do {
            for url in made { published.append(try ToolImaging.publish(url, as: url.lastPathComponent, in: beside)) }
          } catch {
            ToolImaging.takeBack(published)
            throw error
          }
          return published
        }
        let urls = try await withTaskCancellationHandler { try await worker.value } onCancel: {
          job.cancel()
          worker.cancel()
        }
        Self.lastCrop = (made.map { $0.normalised(width: source.width, height: source.height) }, snapshot.trim)
        results = urls
        let text = "Made \(urls.count) photo\(urls.count == 1 ? "" : "s") from \(source.stem)"
        notice = text
        onMade?(urls, text)
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  /// Cuts boxes out into the tray: `ids`, or every remaining box when nil.
  /// Kept losslessly (PNG) until saved in the chosen format. Each cut is
  /// marked on the source, numbered on from the cuts before, and one step of
  /// Undo; the next suggestion is then selected, ready to cut.
  private func cut(_ ids: [String]?) {
    guard !busy, let source, let workspace else { return }
    endRenumber()
    let snapshot = edit
    let made = ids.map { want in edit.boxes.filter { want.contains($0.id) } } ?? included
    guard !made.isEmpty else { return }
    let order = ids == nil ? effectiveOrder : []
    let start = nextNumber
    guard let planned = try? MultiCropBridge.plan(source: source, boxes: made, trim: edit.trim, order: order, start: start) else {
      error = validation
      return
    }
    let format = format
    let beside = beside
    let existing = beside.map(ToolImaging.names(in:)) ?? []
    let keepOriginal = sourceLineage.isEmpty && originalStep == nil
    let store = WorkingCopies.shared.directory
    let replacing = sourceCopy
    let restores = replacing.flatMap { WorkingCopies.shared.copy($0) }
    let previous = orderedIDs
    let job = MediaRenderJob()
    self.job = job
    busy = true
    progress = 0
    phase = made.count == 1 ? "Cutting out \(start)…" : "Cutting out \(made.count)…"
    error = nil
    results = []
    task = Task {
      var finding = false
      defer {
        if !finding { busy = false }
        self.job = nil
      }
      do {
        let worker = Task.detached(priority: .userInitiated) { () throws -> ([URL], WorkingStep?) in
          let files = try MultiCropBridge.export(
            source: source, boxes: made, trim: snapshot.trim, order: order, start: start, format: format, encodeAs: .png,
            existing: existing, workspace: workspace, job: job
          ) { value in Task { @MainActor [weak self] in self?.progress = value } }
          guard keepOriginal, let store else { return (files, nil) }
          return (files, try WorkingCopies.keepOriginal(source.url, name: source.stem, in: store))
        }
        let (urls, original) = try await withTaskCancellationHandler { try await worker.value } onCancel: {
          job.cancel()
          worker.cancel()
        }
        if let original { originalStep = original }
        Self.lastCrop = (made.map { $0.normalised(width: source.width, height: source.height) }, snapshot.trim)
        let lineage = sourceLineage.isEmpty ? (originalStep.map { [$0] } ?? []) : sourceLineage
        let named = urls.map { (url: $0, name: $0.deletingPathExtension().lastPathComponent) }
        let copies = WorkingCopies.shared.add(made: named, tool: .multiCrop, lineage: lineage, format: format,
                                              keywords: source.keywords, folder: beside, replacing: replacing)
        // Cropping a working copy again: the first cut is its next step; the rest are new copies beside it.
        if replacing != nil { sourceCopy = nil }
        var sections: [TakenSection] = []
        for (i, p) in planned.boxes.enumerated() {
          _ = p.number
          guard let box = made.first(where: { $0.id == p.id }) else { continue }
          // The core numbers its plan from 1; the names start at `start`.
          sections.append(TakenSection(box: box, number: start + i, copy: copies.indices.contains(i) ? copies[i] : nil,
                                       restores: i == 0 && copies.first == replacing ? restores : nil))
        }
        let cutIDs = Set(made.map(\.id))
        let old = edit
        edit.boxes.removeAll { cutIDs.contains($0.id) }
        edit.off.subtract(cutIDs)
        edit.order.removeAll { cutIDs.contains($0) }
        edit.taken += sections
        history.record(old, now: edit)
        untouchedFind = false
        refreshThumbnails()
        WorkingCopies.shared.notice = nil
        let names = named.map(\.name)
        notice = names.count == 1 ? "Cut \(start) out · \(names[0]) is in the working copies." : "Cut \(names.count) out into the working copies."
        // The next suggestion, ready to adjust and cut.
        let after = previous.firstIndex { cutIDs.contains($0) }.map { previous[$0...].filter { !cutIDs.contains($0) } } ?? []
        focused = after.first ?? orderedIDs.first
        if edit.boxes.isEmpty {
          // All suggestions cut: Find looks at what's left of the scan.
          busy = false
          finding = true
          find()
        }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  /// After making files: take them back (Trash on the Mac).
  func takeBack() {
    guard !results.isEmpty, beside != nil else { return }
    ToolImaging.takeBack(results)
    results = []
    notice = "Taken back."
  }

  func cancel() {
    job?.cancel()
    task?.cancel()
  }
}
