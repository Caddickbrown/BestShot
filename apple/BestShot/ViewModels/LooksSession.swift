import CoreGraphics
import Foundation
import Observation
import PhotosUI
import SwiftUI

/// Looks: a stack of print and screen effects over one photo, previewed live
/// as sliders move. The original is never written: what's made goes to Photos
/// as a new photo, to the clipboard, or out through Share. Every change to the
/// stack is one step of Undo; a slider drag is one step.
@MainActor @Observable
final class LooksSession {
  // The photo.
  private(set) var name = ""
  /// A private copy of the photo, read for exports.
  private(set) var sourceURL: URL?
  private(set) var pixelSize = CGSize.zero
  /// The photo at preview size, and the stack drawn over it.
  private(set) var base: CGImage?
  private(set) var rendered: CGImage?
  /// The photo's tones (64 luminance bins), drawn under the levels sliders.
  private(set) var histogram: [Double] = []

  var layers: [LookLayer] = [] {
    didSet {
      if layers != oldValue {
        scheduleRender()
        if playing { if hasAnimated { renderMotion() } else { playing = false } }
      }
    }
  }
  var selected: Int?
  /// The parameter the arrow keys change, in the selected layer.
  var focusedParam = 0
  var before = false
  var history = EditHistory<[LookLayer]>()
  /// A row of the panel to scroll to (screenshot runs).
  var scrollTarget: String?
  /// A layer to open the painter on (screenshot runs).
  var paintTarget: Int?
  /// The ink-only export option, where the look allows it.
  var inkOnly = false

  private(set) var saved: [LookPreset] = LookPresetStore().load()
  var builtIns: [LookPreset] { LookSpec.shared.built_in_presets }
  /// The preset last applied, while the stack is still exactly it.
  private(set) var presetName: String?
  private var presetLayers: [LookLayer]?

  var busy = false
  var phase = ""
  var error: String?
  var notice: String?
  /// The last file made, for Share.
  private(set) var made: URL?

  private var renderTask: Task<Void, Never>?
  private var renderAgain = false
  private var work: Task<Void, Never>?
  /// Long side of the live preview.
  static let previewSide = 1400

  var spec: LookSpec { .shared }
  var effects: [LookEffect] { spec.effects }

  init() {}

  // MARK: - Opening

  func open(_ url: URL, name: String? = nil, removeAfter: Bool = false) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Opening image…"
    work = Task {
      defer { busy = false }
      do {
        let (copy, preview, size, tones) = try await Task.detached(priority: .userInitiated) { () throws -> (URL, CGImage, CGSize, [Double]) in
          defer { if removeAfter { ToolPickedFile.remove(url) } }
          let copy = try Self.keep(url)
          let preview = try LookRenderer.shared.load(copy, maxSide: Self.previewSide)
          let size = Self.pixelSize(copy) ?? CGSize(width: preview.width, height: preview.height)
          return (copy, preview, size, LookLevels.histogram(preview))
        }.value
        try Task.checkCancellation()
        self.name = name ?? url.deletingPathExtension().lastPathComponent
        sourceURL = copy
        pixelSize = size
        base = preview
        histogram = tones
        rendered = nil
        made = nil
        notice = nil
        if layers.isEmpty, let first = builtIns.first(where: { $0.name == "Riso poster" }) ?? builtIns.first {
          layers = first.fittedLayers
          presetName = first.name
          presetLayers = layers
          selected = 0
          history.clear()
        }
        scheduleRender()
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  func openPhoto(_ item: PhotosPickerItem) {
    guard !busy else { return }
    busy = true
    error = nil
    phase = "Downloading selected image…"
    work = Task {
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

  /// A copy of the photo in the app's own temporary folder: a Files URL's
  /// access can lapse, and the original is never touched.
  nonisolated private static func keep(_ url: URL) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Looks Source", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let copy = folder.appendingPathComponent(url.lastPathComponent)
    try FileManager.default.copyItem(at: url, to: copy)
    return copy
  }

  nonisolated private static func pixelSize(_ url: URL) -> CGSize? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    let o = props[kCGImagePropertyOrientation] as? Int ?? 1
    return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
  }

  func cancel() {
    work?.cancel()
    busy = false
  }

  // MARK: - Preview

  private func scheduleRender() {
    if renderTask != nil {
      renderAgain = true
    } else {
      startRender()
    }
  }

  private func startRender() {
    guard let base else { return }
    renderAgain = false
    let stack = layers
    renderTask = Task { [weak self] in
      let result: Result<CGImage, Error> = await Task.detached(priority: .userInitiated) {
        Result { try LookRenderer.shared.render(base, layers: stack) }
      }.value
      guard let self else { return }
      switch result {
      case .success(let image):
        self.rendered = image
        if self.error == LookRenderError.kernels.errorDescription { self.error = nil }
      case .failure(let error): self.error = error.localizedDescription
      }
      self.renderTask = nil
      if self.renderAgain { self.startRender() }
    }
  }

  /// What the canvas shows: the moving preview's frame while it plays.
  var shown: CGImage? {
    if before { return base }
    if playing, !motionFrames.isEmpty { return motionFrames[motionIndex % motionFrames.count] }
    return rendered ?? base
  }

  // MARK: - The moving preview

  /// Plays the loop in the editor (a still is still what's saved unless a GIF is asked for).
  var playing = false {
    didSet { if playing != oldValue { playing ? startMotion() : stopMotion() } }
  }
  private(set) var motionFrames: [CGImage] = []
  private(set) var motionIndex = 0
  private var motionTask: Task<Void, Never>?
  private var motionRender: Task<Void, Never>?

  private func startMotion() {
    renderMotion()
    motionTask?.cancel()
    motionTask = Task { [weak self] in
      while !Task.isCancelled {
        let fps = self.map { LookAnimation.timing($0.layers).fps } ?? 10
        try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 / max(fps, 1)))
        guard let self, self.playing else { return }
        if !self.motionFrames.isEmpty { self.motionIndex = (self.motionIndex + 1) % self.motionFrames.count }
      }
    }
  }

  private func stopMotion() {
    motionTask?.cancel(); motionRender?.cancel()
    motionFrames = []; motionIndex = 0
  }

  /// The loop's frames at the preview's size, again whenever the look changes.
  private func renderMotion() {
    guard playing, let base, hasAnimated else { motionFrames = []; return }
    motionRender?.cancel()
    let stack = layers, timing = LookAnimation.timing(stack)
    let small = base
    motionRender = Task { [weak self] in
      let frames: [CGImage] = await Task.detached(priority: .userInitiated) {
        (0..<timing.frames).compactMap { i in
          try? LookRenderer.shared.render(small, layers: stack, time: Double(i) / Double(timing.frames), animate: true)
        }
      }.value
      guard let self, !Task.isCancelled, self.layers == stack else { return }
      self.motionFrames = frames
    }
  }


  // MARK: - The stack

  var selectedLayer: LookLayer? { selected.flatMap { layers.indices.contains($0) ? layers[$0] : nil } }
  var selectedEffect: LookEffect? { selectedLayer.flatMap { spec.effect($0.effect) } }

  func effect(of layer: LookLayer) -> LookEffect? { spec.effect(layer.effect) }

  var hasAnimated: Bool { layers.contains { $0.enabled && (spec.effect($0.effect)?.moves($0) ?? false) } }

  /// Two Ink last: files are in the key colours (black ink, red spot, transparent paper) for Quire.
  var exportsKeys: Bool {
    guard let last = layers.last(where: { $0.enabled }) else { return false }
    return spec.effect(last.effect)?.isKeyColours ?? false
  }

  /// Ink only works when the last layer drawn is a two-colour one.
  var canInkOnly: Bool {
    guard let last = layers.last(where: { $0.enabled }) else { return false }
    return spec.effect(last.effect)?.isInkOnly ?? false
  }

  var exportsInk: Bool { inkOnly && canInkOnly }

  /// One-shot change: one step of Undo.
  func change(_ edit: (inout [LookLayer]) -> Void) {
    let old = layers
    var new = layers
    edit(&new)
    history.record(old, now: new)
    layers = new
    settlePreset()
  }

  func beginDrag() { history.begin(layers) }
  func endDrag() {
    history.end(layers)
    settlePreset()
  }

  private func settlePreset() {
    if let presetLayers, presetLayers != layers { presetName = nil; self.presetLayers = nil }
  }

  func add(_ effectID: String) {
    guard let e = spec.effect(effectID) else { return }
    let layer = e.layer()
    change { $0.append(layer) }
    selected = layers.count - 1
    focusedParam = 0
  }

  func remove(_ i: Int) {
    guard layers.indices.contains(i) else { return }
    change { $0.remove(at: i) }
    selected = layers.isEmpty ? nil : min(i, layers.count - 1)
  }

  func move(_ i: Int, by step: Int) {
    let j = i + step
    guard layers.indices.contains(i), layers.indices.contains(j) else { return }
    change { $0.swapAt(i, j) }
    selected = j
  }

  func toggle(_ i: Int) {
    guard layers.indices.contains(i) else { return }
    change { $0[i].enabled.toggle() }
  }

  func reset(_ i: Int) {
    guard layers.indices.contains(i), let e = spec.effect(layers[i].effect) else { return }
    let fresh = e.layer()
    change {
      $0[i].params = fresh.params
      $0[i].opacity = 1
    }
  }

  /// A parameter set from a control. Sliders call begin/endDrag round it.
  func set(_ key: String, _ value: LookValue, at i: Int) {
    guard layers.indices.contains(i) else { return }
    change { $0[i].params[key] = value }
  }

  func setOpacity(_ value: Double, at i: Int) {
    guard layers.indices.contains(i) else { return }
    change { $0[i].opacity = min(max(value, 0), 1) }
  }

  func select(_ i: Int) {
    guard layers.indices.contains(i) else { return }
    if selected != i { focusedParam = 0 }
    selected = i
  }

  func undo() {
    if let previous = history.undo(layers) {
      layers = previous
      fixSelection()
      settlePreset()
    }
  }

  func redo() {
    if let next = history.redo(layers) {
      layers = next
      fixSelection()
      settlePreset()
    }
  }

  private func fixSelection() {
    if layers.isEmpty { selected = nil } else if selected == nil || selected! >= layers.count { selected = layers.count - 1 }
  }

  // MARK: - Presets

  func apply(_ preset: LookPreset) {
    let fresh = preset.fittedLayers
    change { $0 = fresh }
    presetName = preset.name
    presetLayers = layers
    selected = layers.isEmpty ? nil : 0
    focusedParam = 0
    notice = "\(preset.name) applied."
  }

  func savePreset(named raw: String) {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !layers.isEmpty else { return }
    saved = LookPresetStore().add(LookPreset(name: name, layers: layers))
    presetName = name
    presetLayers = layers
    notice = "Saved the preset \(name)."
  }

  func deletePreset(named name: String) {
    saved = LookPresetStore().delete(named: name)
    if presetName == name { presetName = nil; presetLayers = nil }
    notice = "Deleted the preset \(name)."
  }

  /// The next (or previous) preset, built-in then saved, for the keyboard.
  func stepPreset(_ step: Int) {
    let all = builtIns + saved
    guard !all.isEmpty else { return }
    let at = presetName.flatMap { n in all.firstIndex { $0.name == n } } ?? (step > 0 ? -1 : 0)
    apply(all[(at + step + all.count) % all.count])
  }

  /// The preset as JSON, the format Lokai reads too.
  func presetJSON(named name: String? = nil) -> String {
    let preset = LookPreset(name: name ?? presetName ?? "Look", layers: layers)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return (try? encoder.encode(preset)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
  }

  // MARK: - Keys

  /// The selected layer's adjustable parameters (colours are set by picker).
  var keyParams: [LookParam] { selectedEffect?.params ?? [] }

  func stepParam(_ delta: Int) {
    let n = keyParams.count + 1 // + opacity, last
    guard n > 1 else { return }
    focusedParam = (focusedParam + delta + n) % n
  }

  /// ← / → on the focused parameter: a step (×10 with ⇧), the next option, or on/off.
  func adjust(_ steps: Int) {
    guard let i = selected, layers.indices.contains(i) else { return }
    if focusedParam >= keyParams.count {
      setOpacity(layers[i].opacity + Double(steps) * 0.05, at: i)
      return
    }
    let p = keyParams[focusedParam]
    let current = layers[i].params[p.id] ?? p.defaultValue
    if p.isChoice, let options = p.options, !options.isEmpty {
      let at = options.firstIndex(of: current.text ?? "") ?? 0
      let next = options[((at + (steps > 0 ? 1 : -1)) % options.count + options.count) % options.count]
      set(p.id, .text(next), at: i)
    } else if p.isBool {
      set(p.id, .flag(!(current.flag ?? false)), at: i)
    } else {
      let step = p.step ?? 0.01
      set(p.id, p.fitted(.number((current.number ?? 0) + Double(steps) * step)), at: i)
    }
  }

  func perform(_ command: LooksCommand) -> Bool {
    guard base != nil else { return false }
    switch command {
    case .undo: undo()
    case .redo: redo()
    case .before(let on): before = on
    case .nextLayer, .previousLayer:
      guard !layers.isEmpty else { return false }
      let step = command == .nextLayer ? 1 : -1
      select(((selected ?? -step) + step + layers.count) % layers.count)
    case .moveLayer(let step): if let i = selected { move(i, by: step) }
    case .removeLayer: if let i = selected { remove(i) }
    case .toggleLayer: if let i = selected { toggle(i) }
    case .resetLayer: if let i = selected { reset(i) }
    case .add(let n):
      guard effects.indices.contains(n) else { return false }
      add(effects[n].id)
    case .nextParam: stepParam(1)
    case .previousParam: stepParam(-1)
    case .adjust(let steps): adjust(steps)
    case .opacity(let delta): if let i = selected { setOpacity(layers[i].opacity + delta, at: i) }
    case .preset(let step): stepPreset(step)
    case .inkOnly:
      guard canInkOnly else { return false }
      inkOnly.toggle()
    case .copy: copy()
    case .save: saveToPhotos()
    case .escape:
      if before { before = false } else { return false }
    }
    return true
  }

  // MARK: - Making files

  private var lookName: String {
    if let presetName { return presetName }
    return layers.filter(\.enabled).prefix(2).compactMap { spec.effect($0.effect)?.title }.joined(separator: "-")
  }

  /// The look at full size as a PNG file.
  func makeStill() async throws -> URL {
    guard let sourceURL else { throw LookRenderError.unreadable }
    let stack = layers, keys = exportsKeys, ink = exportsInk && !keys
    let name = LookExport.fileName(stem: self.name, look: lookName, kind: .png, inkOnly: ink, keys: keys)
    let url = try await Task.detached(priority: .userInitiated) { () throws -> URL in
      let full = try LookRenderer.shared.load(sourceURL)
      let image = try LookRenderer.shared.render(full, layers: stack, inkOnly: ink)
      let data = keys ? try LookExport.keysPNG(image) : try LookExport.png(image, inkOnly: ink)
      let url = LookExport.folder.appendingPathComponent(name)
      try data.write(to: url, options: .atomic)
      return url
    }.value
    made = url
    return url
  }

  /// A short loop: a GIF (ink only allowed) or an MP4.
  func makeAnimated(_ kind: LookExport.Kind) async throws -> URL {
    guard let sourceURL else { throw LookRenderError.unreadable }
    let stack = layers, keys = exportsKeys && kind == .gif, ink = exportsInk && kind == .gif && !keys
    let timing = LookAnimation.timing(stack)
    let name = LookExport.fileName(stem: self.name, look: lookName, kind: kind, inkOnly: ink, keys: keys)
    let frames = try await Task.detached(priority: .userInitiated) { () throws -> [CGImage] in
      let small = try LookRenderer.shared.load(sourceURL, maxSide: LookAnimation.maxSide)
      return try (0..<timing.frames).map { i in
        try LookRenderer.shared.render(small, layers: stack, time: Double(i) / Double(timing.frames), animate: true, inkOnly: ink)
      }
    }.value
    let url = LookExport.folder.appendingPathComponent(name)
    if kind == .mp4 {
      try await LookExport.mp4(frames, fps: timing.fps, loops: 3, to: url)
    } else if keys {
      let data = await Task.detached { LookKeyGIF.make(frames.compactMap(LookTwoInk.keyImage), delay: 1.0 / Double(timing.fps)) }.value
      try data.write(to: url, options: .atomic)
    } else {
      let data = try await Task.detached { try LookExport.gif(frames, delay: 1.0 / Double(timing.fps), inkOnly: ink) }.value
      try data.write(to: url, options: .atomic)
    }
    made = url
    return url
  }

  private func working(_ label: String, _ job: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    phase = label
    error = nil
    notice = nil
    work = Task {
      defer { busy = false }
      do { try await job() } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  func copy(animated: Bool = false) {
    working(animated ? "Making the GIF…" : "Copying…") { [self] in
      let url = animated ? try await makeAnimated(.gif) : try await makeStill()
      let data = try Data(contentsOf: url)
      LookExport.copy(data, kind: animated ? .gif : .png, inkOnly: exportsInk || exportsKeys)
      notice = animated ? "Copied the GIF." : exportsKeys ? "Copied in black and red." : exportsInk ? "Copied, ink only." : "Copied."
    }
  }

  func saveToPhotos(_ kind: LookExport.Kind = .png) {
    working(kind == .png ? "Saving…" : kind == .gif ? "Making the GIF…" : "Making the video…") { [self] in
      let url = kind == .png ? try await makeStill() : try await makeAnimated(kind)
      let ok = await PhotoLibraryService.shared.saveFile(url, isVideo: kind == .mp4)
      notice = ok ? "Saved to Photos as a new \(kind == .mp4 ? "video" : "photo"). The original is unchanged."
        : nil
      if !ok { error = "Couldn't save. Allow BestShot to add to Photos in Settings." }
    }
  }

  /// Makes the file for Share, then hands it to `then`.
  func prepareShare(_ kind: LookExport.Kind, then: @escaping (URL) -> Void) {
    working("Making the file…") { [self] in
      let url = kind == .png ? try await makeStill() : try await makeAnimated(kind)
      then(url)
    }
  }
}

enum LooksCommand: Equatable {
  case undo, redo
  case before(Bool)
  case nextLayer, previousLayer
  case moveLayer(Int)
  case removeLayer, toggleLayer, resetLayer
  /// 1–9, 0: add the nth effect.
  case add(Int)
  case nextParam, previousParam
  case adjust(Int)
  case opacity(Double)
  case preset(Int)
  case inkOnly
  case copy, save
  case escape
}

/// The keys in Looks. Pure, so they're tested without a window.
enum LooksKeymap {
  static func command(key: KeyEquivalent, characters: String, modifiers: EventModifiers) -> LooksCommand? {
    let text = characters.lowercased()
    let shift = modifiers.contains(.shift)
    if modifiers.contains(.command) {
      switch text {
      case "z": return shift ? .redo : .undo
      case "c": return .copy
      case "s": return .save
      default: return nil
      }
    }
    if modifiers.contains(.option) {
      switch key {
      case .upArrow: return .moveLayer(-1)
      case .downArrow: return .moveLayer(1)
      default: return nil
      }
    }
    switch key {
    case .tab: return shift ? .previousLayer : .nextLayer
    case .upArrow: return .previousParam
    case .downArrow: return .nextParam
    case .leftArrow: return .adjust(shift ? -10 : -1)
    case .rightArrow: return .adjust(shift ? 10 : 1)
    case .delete, .deleteForward: return .removeLayer
    case .return: return .save
    case .escape: return .escape
    default: break
    }
    switch text {
    case "\\": return .before(true)
    case "e": return .toggleLayer
    case "r": return .resetLayer
    case "p": return .preset(shift ? -1 : 1)
    case "i": return .inkOnly
    case "-", "_": return .opacity(-0.1)
    case "=", "+": return .opacity(0.1)
    default: break
    }
    if text.count == 1, let n = Int(text) { return .add(n == 0 ? 9 : n - 1) }
    return nil
  }

  /// For the hint bar and the list of all keys.
  static let hints: [(String, String)] = [
    ("tab", "Next layer"), ("⌥↑ ⌥↓", "Move layer"), ("↑ ↓", "Setting"), ("← →", "Change"), ("1–0", "Add effect"),
    ("e", "Layer on/off"), ("r", "Reset layer"), ("⌫", "Remove layer"), ("- =", "Opacity"), ("p ⇧P", "Preset"),
    ("i", "Ink only"), ("\\", "Before"), ("⌘C", "Copy"), ("⌘Z", "Undo"), ("↵", "Save to Photos"), ("esc", "Back"),
  ]
}
