import PhotosUI
import SwiftUI

@MainActor @Observable
final class AntiCropSession {
  var source: AntiCropBridge.Source?
  var edit = AntiCropConfiguration()
  var result: URL?
  var error: String?
  var busy = false
  var progress = 0.0
  var phase = ""
  var notice: String?
  /// The source when it's a working copy, and the steps up to the version opened.
  private(set) var sourceCopy: UUID?
  private var sourceLineage: [WorkingStep] = []
  private var originalStep: WorkingStep?
  /// What it's called: the file's name, or the working copy's.
  private(set) var sourceName = ""
  private var workspace: MediaWorkspace?
  private var task: Task<Void, Never>?
  private var job: MediaRenderJob?
  private var undoEdits: [AntiCropConfiguration] = []
  private var applyingUndo = false
  /// The band before a drag began: one drag is one step of Undo, not one per pixel.
  private var adjustStart: AntiCropConfiguration?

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
  var canUndo: Bool { !undoEdits.isEmpty }
  func record(_ old: AntiCropConfiguration) {
    result = nil
    if old.source_ref != edit.source_ref {
      undoEdits = []
      return
    }
    if applyingUndo {
      applyingUndo = false
      return
    }
    if adjustStart != nil { return }
    push(old)
  }
  func beginAdjusting() {
    if adjustStart == nil { adjustStart = edit }
  }
  func endAdjusting() {
    if let start = adjustStart, start != edit { push(start) }
    adjustStart = nil
  }
  private func push(_ old: AntiCropConfiguration) {
    undoEdits.append(old)
    if undoEdits.count > 100 { undoEdits.removeFirst() }
  }
  func undo() {
    if let previous = undoEdits.popLast() {
      applyingUndo = true
      edit = previous
    }
  }
  func reset() {
    guard let source else { return }
    let dimension = edit.axis == "horizontal" ? source.height : source.width
    edit.remove_start_px = max(1, dimension / 3)
    edit.remove_end_px = max(2, dimension * 2 / 3)
  }
  /// A working copy as the source: the cut becomes its next step.
  func openCopy(_ copy: WorkingCopy) {
    guard let url = WorkingCopies.shared.url(copy) else { return }
    open(url, name: "\(copy.name).png", copy: copy)
  }

  func open(_ url: URL, removeAfter: Bool = false, name: String? = nil, copy: WorkingCopy? = nil) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Opening image…"
    task = Task {
      defer { busy = false }
      do {
        let workspace = try self.workspace ?? MediaWorkspace()
        self.workspace = workspace
        let imported = try await Task.detached(priority: .userInitiated) {
          defer { if removeAfter { ToolPickedFile.remove(url) } }
          let staged = try workspace.stage(url)
          do { return try AntiCropBridge.inspect(staged) } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
          }
        }.value
        if Task.isCancelled {
          try? FileManager.default.removeItem(at: imported.url)
          throw CancellationError()
        }
        if let previous = source?.url { try? FileManager.default.removeItem(at: previous) }
        source = imported
        sourceName = name ?? url.lastPathComponent
        sourceCopy = copy?.id
        sourceLineage = copy?.lineage ?? []
        originalStep = nil
        notice = nil
        edit.source_ref = sourceName
        reset()
        undoEdits = []
        result = nil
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
          throw MediaToolError.message(
            "Photos could not provide this image. Try exporting it to Files first.")
        }
        if Task.isCancelled {
          ToolPickedFile.remove(picked.url)
          throw CancellationError()
        }
        busy = false
        open(picked.url, removeAfter: true)
      } catch {
        busy = false
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
  /// Export: the cut photo goes in the tray as a working copy. With `save`,
  /// the one step of before: the PNG itself, to save to Photos or share.
  func export(save: Bool = false) {
    guard save else { return exportCopy() }
    guard !busy, let source, let workspace else { return }
    let snapshot = edit
    let job = MediaRenderJob()
    self.job = job
    busy = true
    progress = 0
    phase = "Exporting original pixels…"
    error = nil
    result = nil
    task = Task {
      defer {
        busy = false
        self.job = nil
      }
      do {
        let worker = Task.detached(priority: .userInitiated) {
          try AntiCropBridge.export(source: source, edit: snapshot, workspace: workspace, job: job)
          { value in
            Task { @MainActor [weak self] in self?.progress = value }
          }
        }
        let output = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          job.cancel()
          worker.cancel()
        }
        try Task.checkCancellation()
        result = output
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }
  private func exportCopy() {
    guard !busy, let source, let workspace else { return }
    let snapshot = edit
    let keepOriginal = sourceLineage.isEmpty && originalStep == nil
    let store = WorkingCopies.shared.directory
    let stem = (sourceName as NSString).deletingPathExtension
    let job = MediaRenderJob()
    self.job = job
    busy = true
    progress = 0
    phase = "Exporting original pixels…"
    error = nil
    result = nil
    task = Task {
      defer {
        busy = false
        self.job = nil
      }
      do {
        let worker = Task.detached(priority: .userInitiated) { () throws -> (URL, WorkingStep?) in
          let made = try AntiCropBridge.export(source: source, edit: snapshot, workspace: workspace, job: job) { value in
            Task { @MainActor [weak self] in self?.progress = value }
          }
          guard keepOriginal, let store else { return (made, nil) }
          return (made, try WorkingCopies.keepOriginal(source.url, name: stem, in: store))
        }
        let (output, original) = try await withTaskCancellationHandler { try await worker.value } onCancel: {
          job.cancel()
          worker.cancel()
        }
        if let original { originalStep = original }
        let lineage = sourceLineage.isEmpty ? (originalStep.map { [$0] } ?? []) : sourceLineage
        WorkingCopies.shared.add(made: [(output, "\(stem)-anticrop")], tool: .antiCrop, lineage: lineage, format: .png,
                                 keywords: [], folder: nil, replacing: sourceCopy)
        notice = "Cut · in the working copies. Cut again, crop it, or save it from the tray."
        WorkingCopies.shared.notice = nil
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  func cancel() {
    job?.cancel()
    task?.cancel()
  }
}
