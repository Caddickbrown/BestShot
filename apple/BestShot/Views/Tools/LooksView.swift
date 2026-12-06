import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Looks: print and screen effects (Dither, Halftone, Risograph, Photocopy,
/// Etching, Dot Matrix, ASCII, CRT, Glitch, Pixel Sort) stacked as layers over
/// a photo, previewed live. Presets save a stack; Copy, Share and Save to
/// Photos hand on a new image (or a short GIF or MP4 loop). The original is
/// never changed.
struct LooksView: View {
    /// A photo to open straight away, when started from a project.
    var initial: URL?

    @Environment(\.scenePhase) private var scenePhase
    @State private var session = LooksSession()
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var choosingProject = false
    @State private var zoom: CGFloat = 1
    @State private var naming = false
    @State private var presetName = ""
    @State private var deleting: String?
    @State private var painting: Int?
    @FocusState private var keys: Bool

    var body: some View {
        withPrompts(withLifecycle(withPickers(screen)))
    }

    private var screen: some View {
        VStack(spacing: 0) {
            ScreenHeader(eyebrow: "Tools", title: "Looks", status: status)
            if session.base != nil {
                editor
            } else {
                empty
            }
        }
        .tableSurfaceList()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if session.base != nil {
                ToolbarItem(placement: .primaryAction) { anotherMenu }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if session.base != nil || session.busy { bottomBar }
        }
    }

    private var status: String? {
        guard session.base != nil else { return nil }
        let n = session.layers.filter(\.enabled).count
        let size = "\(Int(session.pixelSize.width)) × \(Int(session.pixelSize.height))"
        return "\(session.presetName ?? "\(n) layer\(n == 1 ? "" : "s")") · \(size)"
    }

    @ViewBuilder
    private var anotherMenu: some View {
        #if os(iOS)
        Menu {
            Button("From Photos") { choosingPhoto = true }
            Button("From Files") { choosingFile = true }
            Button("From a project") { choosingProject = true }
        } label: {
            Label("Another Photo", systemImage: "photo.badge.plus")
        }
        .disabled(session.busy)
        #else
        Button { choosingFile = true } label: { Label("Another Photo", systemImage: "photo.badge.plus") }
            .disabled(session.busy)
            .help("Open another photo")
        #endif
    }

    // MARK: - Nothing open

    private var empty: some View {
        EmptyState(title: "Choose a Photo",
                   message: "Give a photo a printed or on-screen look: dither, halftone, riso, photocopy, etching, dot matrix, ASCII, CRT, glitch or pixel sort. Stack them, save presets, then copy, share or save a new image. The original stays as it is.") {
            if session.busy {
                ProgressView().controlSize(.small)
            } else {
                #if os(iOS)
                ToolSourceButtons(files: { choosingFile = true }, project: { choosingProject = true }) {
                    Button("Choose from Photos") { choosingPhoto = true }.buttonStyle(.looksPrimary)
                }
                #else
                Button("Choose a Photo…") { choosingFile = true }.buttonStyle(.looksPrimary)
                #endif
            }
            if let error = session.error { ToolError(text: error) }
        }
    }

    // MARK: - Editing

    private var editor: some View {
        GeometryReader { box in
            if box.size.width >= 760 {
                HStack(spacing: 0) {
                    canvas
                    Rectangle().fill(Theme.table.rule).frame(width: 1)
                    panel.frame(width: min(400, box.size.width * 0.4))
                }
            } else {
                VStack(spacing: 0) {
                    canvas.frame(height: box.size.height * 0.46)
                    panel
                }
            }
        }
        .focusable(interactions: .edit)
        .focused($keys)
        .focusEffectDisabled()
        .onAppear { keys = true }
        .onKeyPress(phases: [.down, .repeat, .up]) { press in handle(press) }
    }

    private var canvas: some View {
        let image = session.shown
        let size = CGSize(width: image?.width ?? 1, height: image?.height ?? 1)
        return ZoomCanvas(size: size, zoom: $zoom) { _ in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(zoom > 1.5 ? .none : .medium)
                    .accessibilityLabel(session.before ? "The photo as it is" : "The photo with the look")
            }
        }
        .overlay(alignment: .topLeading) {
            if session.before {
                Text("Before").font(.small).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.table.paper, in: RoundedRectangle(cornerRadius: LooksRadius.small))
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var panel: some View {
        ScrollViewReader { proxy in
            form
                .onChange(of: session.paintTarget) { _, target in
                    if let target { painting = target; session.paintTarget = nil }
                }
                .onChange(of: session.scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation { proxy.scrollTo(target, anchor: .top) }
                    session.scrollTarget = nil
                }
        }
    }

    private var form: some View {
        Form {
            layersSection
            if let i = session.selected, session.layers.indices.contains(i), let effect = session.selectedEffect {
                settingsSection(i, effect)
            }
            presetsSection
            exportSection
        }
        .tableForm()
        // On the Mac a Form defaults to two columns, which squeezed the sliders.
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Layers

    private var layersSection: some View {
        TableSection(title: "Layers") {
            if session.layers.isEmpty {
                FormNote("No effects yet. Add one, or pick a preset.")
            }
            ForEach(Array(session.layers.enumerated()), id: \.element.id) { i, layer in
                layerRow(i, layer)
            }
            addMenu
        } footer: {
            FormNote("Each layer works on the one above it.")
        }
    }

    private func layerRow(_ i: Int, _ layer: LookLayer) -> some View {
        let isSelected = session.selected == i
        let effect = session.effect(of: layer)
        return HStack(spacing: 0) {
            ToolIcon(label: layer.enabled ? "Turn off \(effect?.title ?? "layer")" : "Turn on \(effect?.title ?? "layer")",
                     symbol: layer.enabled ? "eye" : "eye.slash", key: isSelected ? "E" : nil) { session.toggle(i) }
            Button { session.select(i); keys = true } label: {
                HStack(spacing: 8) {
                    Text(isSelected ? "›" : " ").font(.row).foregroundStyle(Theme.table.accent).frame(width: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effect?.title ?? layer.effect).font(.row)
                            .foregroundStyle(layer.enabled ? Theme.table.ink : Theme.table.muted)
                            .strikethrough(!layer.enabled)
                        Text(summary(layer, effect)).font(.small).foregroundStyle(Theme.table.muted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            if isSelected {
                ToolIcon(label: "Move up", symbol: "arrow.up", key: "⌥↑") { session.move(i, by: -1) }.disabled(i == 0)
                ToolIcon(label: "Move down", symbol: "arrow.down", key: "⌥↓") { session.move(i, by: 1) }
                    .disabled(i >= session.layers.count - 1)
                Button { session.remove(i) } label: {
                    Image(systemName: "minus.circle").font(.system(size: 17)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.table.accent)
                .help("Remove this layer (⌫). Undo brings it back.")
                .accessibilityLabel("Remove \(effect?.title ?? "layer")")
            }
        }
        .listRowBackground(isSelected ? Theme.table.tile : Theme.table.paper)
    }

    private func summary(_ layer: LookLayer, _ effect: LookEffect?) -> String {
        guard let effect else { return "Not known here; kept in presets" }
        var parts = effect.params.prefix(2).map { p in "\(p.title) \(p.describe(layer.params[p.id] ?? p.defaultValue))" }
        if layer.opacity < 0.999 { parts.append("\(Int((layer.opacity * 100).rounded()))%") }
        return parts.joined(separator: " · ")
    }

    private var addMenu: some View {
        Menu {
            ForEach(Array(session.effects.enumerated()), id: \.element.id) { n, e in
                Button(n < 10 ? "\(e.title)  \(n == 9 ? 0 : n + 1)" : e.title) { session.add(e.id) }
            }
        } label: {
            Label("Add effect", systemImage: "plus").font(.row).frame(minHeight: 44)
        }
        .help("Add an effect (1–9, 0)")
    }

    // MARK: Settings

    private func settingsSection(_ i: Int, _ effect: LookEffect) -> some View {
        let layer = session.layers[i]
        let indexed = Array(effect.params.enumerated())
        let own = indexed.filter { !LookLevels.ids.contains($0.element.id) }
        let levels = indexed.filter { LookLevels.ids.contains($0.element.id) }
        return TableSection(title: effect.title) {
            ForEach(own.filter { Self.shown($0.element, layer) }, id: \.element.id) { n, p in
                if p.isMask { paintRow(i, layer) } else { paramRow(i, layer, p, focused: session.focusedParam == n) }
            }
            if effect.hasLevels && !levels.isEmpty {
                levelsHeader(layer)
                ForEach(levels, id: \.element.id) { n, p in
                    paramRow(i, layer, p, focused: session.focusedParam == n)
                }
            }
            ForEach(effect.colors) { c in colourRow(i, layer, c) }
            opacityRow(i, layer, focused: session.focusedParam >= effect.params.count)
            HStack {
                Button("Reset to defaults") { session.reset(i) }.buttonStyle(.text)
                Spacer()
            }
        } footer: {
            FormNote(effect.about)
        }
    }

    @ViewBuilder
    private func paramRow(_ i: Int, _ layer: LookLayer, _ p: LookParam, focused: Bool) -> some View {
        let value = layer.params[p.id] ?? p.defaultValue
        if p.isChoice, let options = p.options {
            let binding = Binding<String>(get: { value.text ?? "" }, set: { session.set(p.id, .text($0), at: i) })
            if options.count <= 4 && options.allSatisfy({ p.title(ofOption: $0).count <= 12 }) {
                VStack(alignment: .leading, spacing: 6) {
                    rowLabel(p.title, focused: focused)
                    Picker(p.title, selection: binding) {
                        ForEach(options, id: \.self) { Text(p.title(ofOption: $0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            } else {
                Picker(selection: binding) {
                    ForEach(options, id: \.self) { Text(p.title(ofOption: $0)).tag($0) }
                } label: { rowLabel(p.title, focused: focused) }
            }
        } else if p.isBool {
            Toggle(isOn: Binding(get: { value.flag ?? false }, set: { session.set(p.id, .flag($0), at: i) })) {
                rowLabel(p.title, focused: focused)
            }
        } else {
            let binding = Binding<Double>(get: { value.number ?? 0 }, set: { session.set(p.id, p.fitted(.number($0)), at: i) })
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    rowLabel(p.title, focused: focused)
                    Spacer()
                    Text(p.describe(value)).font(.small).monospacedDigit().foregroundStyle(Theme.table.muted)
                }
                Slider(value: binding, in: p.range, step: p.step ?? 0.01) { editing in
                    if editing { session.beginDrag() } else { session.endDrag() }
                }
                .accessibilityLabel(p.title)
                .accessibilityValue(p.describe(value))
            }
        }
    }

    /// Two Ink's settings that only matter with another one on.
    static func shown(_ p: LookParam, _ layer: LookLayer) -> Bool {
        guard layer.effect == "two-ink" else { return true }
        switch p.id {
        case "spot_threshold": return layer.text("spot_tone") != "none"
        case "spot_hue", "spot_tolerance": return layer.flag("spot_colour")
        case "fps", "seconds": return layer.text("motion") != "none"
        default: return true
        }
    }

    /// Two Ink: paint the red areas by hand, on top of Tone and Colour.
    private func paintRow(_ i: Int, _ layer: LookLayer) -> some View {
        let painted = !layer.text("mask").isEmpty
        return HStack {
            Button { painting = i } label: {
                Label(painted ? "Paint again" : "Paint the red areas", systemImage: "paintbrush.pointed").font(.row)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.table.accent)
            .accessibilityIdentifier("looks.paint")
            Spacer()
            Text(painted ? "Painted" : "On top of tone and colour").font(.small).foregroundStyle(Theme.table.muted)
        }
        .frame(minHeight: 44)
        // The icon would push the row's hairline in; keep it in line with the others.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .id("looks.paint.row")
    }

    /// Levels: a heading and the photo's tones with the two points marked.
    private func levelsHeader(_ layer: LookLayer) -> some View {
        let black = layer.params["black_point"]?.number ?? LookLevels.defaultBlack
        let white = layer.params["white_point"]?.number ?? LookLevels.defaultWhite
        let p = LookLevels.points(black: black, white: white)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Levels").font(.row)
                Spacer()
                Text("Shapes the tones before the effect").font(.small).foregroundStyle(Theme.table.muted)
            }
            LooksTonalStrip(histogram: session.histogram, black: p.black, white: p.white,
                            midtones: layer.params["midtones"]?.number ?? 1)
                .frame(height: 46)
        }
        .padding(.vertical, 4)
        .id("looks.levels")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Levels")
        .accessibilityValue("Black point \(Int((p.black * 100).rounded())), white point \(Int((p.white * 100).rounded()))")
    }

    private func rowLabel(_ title: String, focused: Bool) -> some View {
        HStack(spacing: 6) {
            if focused && keys { Text("›").foregroundStyle(Theme.table.accent) }
            Text(title).font(.row)
        }
    }

    private func colourRow(_ i: Int, _ layer: LookLayer, _ c: LookColour) -> some View {
        let hex = layer.params[c.id]?.text ?? c.default
        let binding = Binding<Color>(get: { Color(hexString: hex) ?? .black }, set: { session.set(c.id, .text(Theme.hex($0)), at: i) })
        return ColorPicker(selection: binding, supportsOpacity: false) {
            HStack {
                Text(c.title).font(.row)
                Spacer()
                Text(hex).font(.small).foregroundStyle(Theme.table.muted)
            }
        }
        .frame(minHeight: 44)
    }

    private func opacityRow(_ i: Int, _ layer: LookLayer, focused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                rowLabel("Opacity", focused: focused)
                Spacer()
                Text("\(Int((layer.opacity * 100).rounded()))%").font(.small).monospacedDigit().foregroundStyle(Theme.table.muted)
            }
            Slider(value: Binding(get: { layer.opacity }, set: { session.setOpacity($0, at: i) }), in: 0...1, step: 0.05) { editing in
                if editing { session.beginDrag() } else { session.endDrag() }
            }
            .accessibilityLabel("Opacity")
        }
    }

    // MARK: Presets

    private var presetsSection: some View {
        TableSection(title: "Presets") {
            ForEach(session.builtIns) { preset in presetRow(preset, saved: false) }
            ForEach(session.saved) { preset in presetRow(preset, saved: true) }
            HStack(spacing: Theme.Space.actions) {
                Button("Save as preset…") {
                    presetName = session.presetName ?? ""
                    naming = true
                }
                .disabled(session.layers.isEmpty)
                Button("Copy as text") { copyPresetJSON() }
                    .disabled(session.layers.isEmpty)
                    .help("The preset as JSON, which Lokai reads too")
                Spacer()
            }
            .buttonStyle(.text)
        } footer: {
            FormNote("P and ⇧P step through them.")
        }
    }

    private func presetRow(_ preset: LookPreset, saved: Bool) -> some View {
        let current = session.presetName == preset.name
        return HStack(spacing: 0) {
            Button { session.apply(preset) } label: {
                HStack(spacing: 8) {
                    Text(current ? "›" : " ").foregroundStyle(Theme.table.accent).frame(width: 10)
                    Text(preset.name).font(.row)
                    Text(preset.layers.compactMap { LookSpec.shared.effect($0.effect)?.title }.joined(separator: " + "))
                        .font(.small).foregroundStyle(Theme.table.muted).lineLimit(1)
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? [.isSelected, .isButton] : .isButton)
            if saved {
                Button { deleting = preset.name } label: {
                    Image(systemName: "trash").font(.system(size: 15)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.table.accent)
                .help("Delete this preset")
                .accessibilityLabel("Delete the preset \(preset.name)")
            }
        }
    }

    private func copyPresetJSON() {
        let json = session.presetJSON()
        #if os(iOS)
        UIPasteboard.general.string = json
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        #endif
        session.notice = "Copied the preset as text."
    }

    // MARK: Export

    private var exportSection: some View {
        TableSection(title: "Export") {
            if session.canInkOnly {
                Toggle(isOn: $session.inkOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ink only (follows the theme)").font(.row)
                        Text("Paper becomes see-through; Quire draws the ink in its text colour, light or dark.")
                            .font(.small).foregroundStyle(Theme.table.muted)
                    }
                }
                .help("Ink only (I)")
            }
            if session.exportsKeys {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Black and red for Quire").font(.row)
                    Text("Saves black ink and red spot on transparent paper; Quire draws them in its ink and accent colours.")
                        .font(.small).foregroundStyle(Theme.table.muted)
                }
            }
            if session.hasAnimated {
                Toggle(isOn: $session.playing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Play the motion").font(.row)
                        Text("Moves the preview. Saving makes a still unless you save the loop.").font(.small).foregroundStyle(Theme.table.muted)
                    }
                }
                .accessibilityIdentifier("looks.play")
                VStack(alignment: .leading, spacing: 8) {
                    let timing = LookAnimation.timing(session.layers)
                    Text("A short loop (\(timing.frames) frames, \(String(format: "%g", Double(timing.frames) / Double(timing.fps))) s) shows it moving.")
                        .font(.small).foregroundStyle(Theme.table.muted)
                    HStack(spacing: Theme.Space.actions) {
                        Button("Save GIF") { session.saveToPhotos(.gif) }
                        Button("Save MP4") { session.saveToPhotos(.mp4) }
                        Button("Copy GIF") { session.copy(animated: true) }
                        ShareLink(item: LookShareFile(session: session, kind: .gif),
                                  preview: SharePreview("\(session.name) loop")) { Text("Share GIF") }
                    }
                    .buttonStyle(.text)
                    .disabled(session.busy)
                }
            }
            #if os(macOS)
            HStack {
                Button("Save to Folder…") { saveToFolder() }.buttonStyle(.text).disabled(session.busy)
                Spacer()
            }
            #endif
        } footer: {
            FormNote(session.exportsKeys
                     ? "Saves a PNG in black and red only (.keys.png) at full size; the GIF loop is too."
                     : session.exportsInk
                     ? "Saves a PNG marked as ink only (.ink.png) at full size; the GIF loop is marked too."
                     : "Saves a new PNG at full size. The original isn't changed.")
        }
    }

    #if os(macOS)
    private func saveToFolder() {
        session.prepareShare(.png) { url in
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url.lastPathComponent
            panel.allowedContentTypes = [.png]
            guard panel.runModal() == .OK, let target = panel.url else { return }
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.copyItem(at: url, to: target)
                session.notice = "Saved to \(target.deletingLastPathComponent().lastPathComponent)."
            } catch { session.error = error.localizedDescription }
        }
    }
    #endif

    // MARK: - Bottom

    private var bottomBar: some View {
        BottomBar {
            if session.busy {
                HStack {
                    Text(session.phase).font(.note).foregroundStyle(Theme.table.muted)
                    Spacer()
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: session.cancel).buttonStyle(.text)
                }
            } else {
                if let error = session.error { ToolError(text: error) } else if let notice = session.notice { FormNote(notice) }
                HStack(spacing: 0) {
                    ToolIcon(label: "Undo", symbol: "arrow.uturn.backward", key: "⌘Z") { session.undo() }
                        .disabled(!session.history.canUndo)
                    ToolIcon(label: "Redo", symbol: "arrow.uturn.forward", key: "⇧⌘Z") { session.redo() }
                        .disabled(!session.history.canRedo)
                    ToolIcon(label: session.before ? "Show the look" : "Show before", symbol: "square.split.2x1", key: "\\",
                             active: session.before) { session.before.toggle() }
                    ToolIcon(label: "Copy", symbol: "doc.on.doc", key: "⌘C") { session.copy() }
                        .disabled(session.layers.isEmpty)
                    ShareLink(item: LookShareFile(session: session, kind: .png), preview: SharePreview(session.name)) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 17)).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .help("Share")
                    .accessibilityLabel("Share")
                    Spacer()
                    Button("Save to Photos") { session.saveToPhotos() }
                        .buttonStyle(.looksPrimary)
                        .disabled(session.layers.isEmpty)
                        .help("Save the look to Photos as a new photo (↵)")
                }
            }
        }
    }

    // MARK: - Keys

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard let command = LooksKeymap.command(key: press.key, characters: press.characters, modifiers: press.modifiers)
        else { return .ignored }
        if case .before = command {
            if press.phase == .repeat { return .handled }
            return session.perform(.before(press.phase == .down)) ? .handled : .ignored
        }
        guard press.phase != .up else { return .ignored }
        return session.perform(command) ? .handled : .ignored
    }

    // MARK: - Plumbing

    private func withPickers<V: View>(_ base: V) -> some View {
        base
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images, photoLibrary: .shared())
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let url): session.open(url)
                case .failure(let error): session.error = error.localizedDescription
                }
            }
            .sheet(isPresented: $choosingProject) {
                ToolProjectPicker(kind: .image) { urls in if let url = urls.first { session.open(url) } }
            }
            .onChange(of: photo) { _, item in
                if let item {
                    session.openPhoto(item)
                    photo = nil
                }
            }
    }

    private func withLifecycle<V: View>(_ base: V) -> some View {
        base
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && session.busy {
                    session.cancel()
                    session.error = "Stopped when BestShot went into the background. Keep it open while saving."
                }
            }
            .task {
                if let initial, session.base == nil {
                    session.open(initial)
                }
                #if DEBUG
                if session.base == nil, let demo = LooksDemo.request { LooksDemo.start(session, demo) }
                #endif
            }
            .onAppear { ToolHolder.shared.show(.looks(session)) }
            .onDisappear {
                session.cancel()
                ToolHolder.shared.hide(session)
            }
    }

    private func withPrompts<V: View>(_ base: V) -> some View {
        base
            .alert("Save as preset", isPresented: $naming) {
                TextField("Name", text: $presetName)
                Button("Save") { session.savePreset(named: presetName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A preset with the same name is replaced.")
            }
            .sheet(isPresented: Binding(get: { painting != nil }, set: { if !$0 { painting = nil } })) {
                if let i = painting { LooksPaintView(session: session, index: i) }
            }
            .confirmationDialog("Delete the preset “\(deleting ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete Preset", role: .destructive) {
                    if let name = deleting { session.deletePreset(named: name) }
                    deleting = nil
                }
                Button("Cancel", role: .cancel) { deleting = nil }
            }
    }
}

/// The file Share hands on, made when the share sheet asks for it.
struct LookShareFile: Transferable {
    let session: LooksSession
    let kind: LookExport.Kind

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            SentTransferredFile(try await item.make(.png))
        }
        .exportingCondition { $0.kind == .png }
        FileRepresentation(exportedContentType: .gif) { item in
            SentTransferredFile(try await item.make(.gif))
        }
        .exportingCondition { $0.kind == .gif }
    }

    @MainActor
    private func make(_ kind: LookExport.Kind) async throws -> URL {
        kind == .png ? try await session.makeStill() : try await session.makeAnimated(kind)
    }
}

/// The photo's tones as a small histogram over a black-to-white strip, with
/// the black and white points marked and the tones they clip shaded.
struct LooksTonalStrip: View {
    var histogram: [Double]
    var black: Double
    var white: Double
    var midtones: Double

    var body: some View {
        Canvas { ctx, size in
            let barsH = size.height - 12
            let peak = max(histogram.max() ?? 0, 1e-6)
            if !histogram.isEmpty {
                let w = size.width / CGFloat(histogram.count)
                var bars = Path()
                for (k, v) in histogram.enumerated() {
                    // Square root keeps a few big bins from flattening the rest.
                    let h = CGFloat((v / peak).squareRoot()) * barsH
                    bars.addRect(CGRect(x: CGFloat(k) * w, y: barsH - h, width: max(w - 0.5, 0.5), height: h))
                }
                ctx.fill(bars, with: .color(Theme.table.muted.opacity(0.55)))
            }
            // The strip shows what each input tone becomes.
            let strip = CGRect(x: 0, y: barsH + 3, width: size.width, height: 9)
            let stops = (0...16).map { k -> Gradient.Stop in
                let v = LookLevels.tone(Double(k) / 16, black: black, white: white, midtones: midtones)
                return .init(color: Color(.sRGB, white: v, opacity: 1), location: CGFloat(k) / 16)
            }
            ctx.fill(Path(roundedRect: strip, cornerRadius: 2),
                     with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: size.width, y: 0)))
            ctx.stroke(Path(roundedRect: strip, cornerRadius: 2), with: .color(Theme.table.rule), lineWidth: 0.5)
            // Clipped ends, then the two points.
            let bx = CGFloat(black) * size.width, wx = CGFloat(white) * size.width
            ctx.fill(Path(CGRect(x: 0, y: 0, width: bx, height: barsH)), with: .color(Theme.table.ink.opacity(0.12)))
            ctx.fill(Path(CGRect(x: wx, y: 0, width: size.width - wx, height: barsH)), with: .color(Theme.table.ink.opacity(0.12)))
            for x in [bx, wx] {
                var line = Path()
                line.move(to: CGPoint(x: min(max(x, 1), size.width - 1), y: 0))
                line.addLine(to: CGPoint(x: min(max(x, 1), size.width - 1), y: size.height))
                ctx.stroke(line, with: .color(Theme.table.accent), lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

/// App Kit's corner radii for Looks' own shapes (8 / 16 / 26).
enum LooksRadius {
    static let small: CGFloat = 8
    static let medium: CGFloat = 16
    static let large: CGFloat = 26
}

/// The screen's one main action: filled, with App Kit's small radius (no pill).
struct LooksPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.pill)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(Theme.table.accentInk)
            .background(Theme.table.accent.opacity(configuration.isPressed ? 0.8 : enabled ? 1 : 0.4),
                        in: RoundedRectangle(cornerRadius: LooksRadius.small))
            .contentShape(RoundedRectangle(cornerRadius: LooksRadius.small))
    }
}

extension ButtonStyle where Self == LooksPrimaryButtonStyle {
    static var looksPrimary: LooksPrimaryButtonStyle { LooksPrimaryButtonStyle() }
}

#if DEBUG
/// Screenshot runs: `BESTSHOT_LOOKS_DEMO=<preset name>` opens Looks on a made-up
/// test photo with that preset (and `BESTSHOT_LOOKS_LAYER=<n>` selects a layer).
enum LooksDemo {
    static var request: String? { ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_DEMO"] }

    @MainActor
    static func start(_ session: LooksSession, _ preset: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Looks-test-photo.png")
        if let data = try? LookExport.png(testPhoto(), inkOnly: false) { try? data.write(to: url) }
        session.open(url, name: "Test photo")
        Task {
            while session.base == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            if let p = (session.builtIns + session.saved).first(where: { $0.name == preset }) { session.apply(p) }
            if let n = ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_LAYER"].flatMap(Int.init) { session.select(n) }
            if ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_INK"] != nil { session.inkOnly = true }
            // BESTSHOT_LOOKS_LEVELS=<black>,<white>[,<midtones>] sets the selected layer's levels.
            if let v = ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_LEVELS"], let i = session.selected {
                let n = v.split(separator: ",").compactMap { Double($0) }
                if n.count >= 2 {
                    session.set("black_point", .number(n[0]), at: i)
                    session.set("white_point", .number(n[1]), at: i)
                    if n.count >= 3 { session.set("midtones", .number(n[2]), at: i) }
                }
            }
            if ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_PLAY"] != nil, let i = session.selected {
                session.set("motion", .text("flicker"), at: i)
                session.playing = true
            }
            if ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_PAINTED"] != nil, let i = session.selected, let base = session.base {
                var m = LooksMask(width: base.width, height: base.height)
                m.fill([CGPoint(x: base.width / 2, y: base.height / 10), CGPoint(x: base.width * 9 / 10, y: base.height / 10),
                        CGPoint(x: base.width * 9 / 10, y: base.height * 6 / 10), CGPoint(x: base.width / 2, y: base.height * 6 / 10)],
                       feather: 12, tool: .add)
                if let id = try? LookMaskStore.save(m) { session.set("mask", .text(id), at: i) }
            }
            if let target = ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_SCROLL"] {
                try? await Task.sleep(nanoseconds: 600_000_000)
                session.scrollTarget = target == "paint" ? "looks.paint.row" : "looks.levels"
            }
            if ProcessInfo.processInfo.environment["BESTSHOT_LOOKS_OPEN_PAINT"] != nil {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                session.paintTarget = session.selected
            }
            session.notice = nil
        }
    }

    /// A sky, a sun, hills and a striped foreground: tones and edges every look shows.
    static func testPhoto() -> CGImage {
        let w = 1200, h = 900
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [
            CGColor(srgbRed: 0.98, green: 0.62, blue: 0.38, alpha: 1), CGColor(srgbRed: 0.22, green: 0.36, blue: 0.62, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h / 3), end: CGPoint(x: 0, y: h), options: [])
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.55, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 760, y: 470, width: 220, height: 220))
        ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.32, blue: 0.22, alpha: 1))
        ctx.move(to: CGPoint(x: 0, y: 0))
        for x in stride(from: 0, through: w, by: 20) {
            ctx.addLine(to: CGPoint(x: Double(x), y: 330 + 70 * sin(Double(x) / 160) + 40 * sin(Double(x) / 57)))
        }
        ctx.addLine(to: CGPoint(x: w, y: 0))
        ctx.fillPath()
        for k in 0..<8 {
            ctx.setFillColor(CGColor(srgbRed: 0.1 + 0.1 * Double(k), green: 0.2, blue: 0.15, alpha: 1))
            ctx.fill(CGRect(x: 0, y: k * 30, width: w, height: 15))
        }
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 180, y: 120, width: 60, height: 330))
        ctx.fillEllipse(in: CGRect(x: 100, y: 380, width: 220, height: 200))
        return ctx.makeImage()!
    }
}
#endif
