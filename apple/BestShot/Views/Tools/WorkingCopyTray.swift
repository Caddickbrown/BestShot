import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Where Save sends working copies from this screen.
enum TraySave {
    /// iPhone and iPad: Photos (and Save to Files… in the menu).
    case photos
    /// The Mac's Tools: a folder chosen when saving.
    case chooseFolder
    /// Folders: beside the photos, in this folder.
    case beside(URL)

    static var standard: TraySave {
        #if os(macOS)
        return .chooseFolder
        #else
        return .photos
        #endif
    }
}

/// The working copies, along the bottom of every photo tool: what Make put
/// there, waiting to be cropped again, glued, stepped back, saved or
/// discarded. Tap to select; Save and Discard act on the selection, or on all.
///
/// Keys (Mac and iPad keyboards), beside Folders' ⌥⌘C and ⌥⌘G:
/// ⌥⌘S save · ⌥⌘⌫ discard · ⌥⌘Z bring back · ⌥⌘← step back ·
/// ⌥⌘→ step forward · ⌥⌘O start again from the original ·
/// ⌥⌘C crop again · ⌥⌘G glue.
struct WorkingCopyTray: View {
    /// The tool it's in: copies sent to it are taken here, not by switching.
    let tool: WorkingTool?
    var save: TraySave = .standard
    /// The tool showing takes copies: Multi Crop opens one, Glue adds them.
    var take: (([WorkingCopy]) -> Void)?
    /// Folders: files saved beside the photos, to scan them in.
    var onSaved: (([URL], String) -> Void)?

    @Environment(\.openTool) private var openTool
    @State private var tray = WorkingCopies.shared
    @State private var confirmingDiscardAll = false
    #if os(iOS)
    @State private var moving: (folder: URL, files: [URL], ids: Set<UUID>)?
    @State private var showingMover = false
    #endif

    var body: some View {
        if !tray.isEmpty || tray.canUndoDiscard {
            VStack(alignment: .leading, spacing: 4) {
                header
                if tray.expanded && !tray.isEmpty { strip }
                if tray.expanded, !tray.selection.isEmpty { actions }
                if let notice = tray.notice { FormNote(notice) }
            }
            .padding(.horizontal, Theme.Space.screen)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.table.background)
            .overlay(alignment: .top) { HairlineRule() }
            .confirmationDialog("Discard all \(tray.copies.count) working copies?", isPresented: $confirmingDiscardAll) {
                Button("Discard All", role: .destructive) { tray.discard(Set(tray.copies.map(\.id))) }
            } message: {
                Text("Undo brings them back. Nothing has been saved, and the originals are untouched.")
            }
            #if os(iOS)
            .fileMover(isPresented: $showingMover, files: moving?.files ?? []) { result in
                guard let moving else { return }
                if case .success = result {
                    tray.finish(saved: moving.ids)
                    tray.notice = "Saved \(moving.ids.count) to Files."
                }
                try? FileManager.default.removeItem(at: moving.folder)
                self.moving = nil
            }
            #endif
        }
    }

    // MARK: - The line that's always there

    private var header: some View {
        HStack(spacing: 0) {
            Button { tray.expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: tray.expanded ? "chevron.down" : "chevron.up").font(.system(size: 12))
                    Text(tray.isEmpty ? "No working copies" : tray.summary).font(.note).monospacedDigit()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.table.muted)
            .help(tray.expanded ? "Fold the working copies away" : "Show the working copies")
            .accessibilityLabel(tray.isEmpty ? "No working copies" : tray.summary)
            Spacer(minLength: 8)
            if tray.canUndoDiscard {
                ToolIcon(label: "Bring back what was discarded", symbol: "arrow.uturn.backward.circle", key: "⌥⌘Z") { tray.undoDiscard() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
            }
            if !tray.isEmpty {
                moreMenu
                Button(saveTitle) { saveChosen() }
                    .buttonStyle(.pill)
                    .disabled(tray.saving)
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .help("\(saveHelp) (⌥⌘S)")
            }
        }
    }

    private var countWord: String {
        tray.selection.isEmpty ? (tray.copies.count == 1 ? "" : " All") : (tray.selection.count == 1 && tray.copies.count == 1 ? "" : " \(tray.selection.count)")
    }
    private var saveTitle: String {
        if tray.saving { return "Saving…" }
        switch save {
        case .chooseFolder: return "Save\(countWord)…"
        default: return "Save\(countWord)"
        }
    }
    private var saveHelp: String {
        switch save {
        case .photos: return "Save to Photos"
        case .chooseFolder: return "Save to a folder"
        case .beside: return "Save beside the originals"
        }
    }

    private var moreMenu: some View {
        Menu {
            #if os(iOS)
            Button("Save\(countWord) to Files…") { saveToFiles() }
            #endif
            Button(tray.selection.isEmpty ? "Discard All…" : "Discard \(tray.selection.count)") {
                if tray.selection.isEmpty { confirmingDiscardAll = true } else { tray.discard(tray.selection) }
            }
            if !tray.selection.isEmpty {
                Button("Discard All…") { confirmingDiscardAll = true }
                Button("Select None") { tray.selection = [] }
            } else {
                Button("Select All") { tray.selection = Set(tray.copies.map(\.id)) }
            }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Working copies")
        .accessibilityLabel("Working copy options")
        .background {
            // The keys for the menu's discard, which a Menu can't carry itself.
            Button("Discard") {
                if tray.selection.isEmpty { confirmingDiscardAll = true } else { tray.discard(tray.selection) }
            }
            .keyboardShortcut(.delete, modifiers: [.command, .option])
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    // MARK: - The copies

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tray.copies) { copy in
                    tile(copy)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func tile(_ copy: WorkingCopy) -> some View {
        let selected = tray.selection.contains(copy.id)
        return Button { tray.toggle(copy.id) } label: {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image = tray.thumbnail(copy) {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else {
                            Rectangle().fill(Theme.table.tile)
                        }
                    }
                    .frame(width: 64, height: 56)
                    .background(Theme.table.tile)
                    .overlay { Rectangle().stroke(selected ? Theme.table.accent : Theme.table.rule, lineWidth: selected ? 3 : 1) }
                    if copy.steps.count > 1 {
                        Text("\(copy.current + 1)/\(copy.steps.count)")
                            .font(.mono(9, medium: true))
                            .padding(.horizontal, 3)
                            .background(Theme.table.background.opacity(0.85))
                            .foregroundStyle(Theme.table.ink)
                    }
                }
                Text(copy.name).font(.small).lineLimit(1).truncationMode(.middle).frame(width: 64)
                    .foregroundStyle(selected ? Theme.table.accent : Theme.table.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(copy.name) · \(copy.step.width) × \(copy.step.height) · \(copy.historyLine)")
        .accessibilityLabel("\(copy.name), \(copy.historyLine)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { menu(for: copy) }
    }

    @ViewBuilder
    private func menu(for copy: WorkingCopy) -> some View {
        if canSend(.multiCrop) { Button("Multi Crop Again") { send([copy], to: .multiCrop) } }
        if copy.steps[0].tool == .original, tool == .multiCrop || openTool != nil {
            Button("Open Its Original in Multi Crop") {
                // Through the request, so the tool showing picks it up too.
                tray.send([copy.id], to: .multiCrop, original: true)
                if tool != .multiCrop { openTool?(.multiCrop) }
                tray.selection = []
            }
        }
        #if os(iOS)
        if canSend(.antiCrop) { Button("Anti-Crop") { send([copy], to: .antiCrop) } }
        #endif
        if tool == .glue { Button("Add to Glue") { send([copy], to: .glue) } }
        Divider()
        Button("Step Back") { tray.stepBack(copy.id) }.disabled(!copy.canStepBack)
        Button("Step Forward") { tray.stepForward(copy.id) }.disabled(!copy.canStepForward)
        Button("Start Again from the Original") { tray.startAgain(copy.id) }.disabled(!copy.canStartAgain)
        Divider()
        Button("Move Earlier") { tray.move(copy.id, by: -1) }
        Button("Move Later") { tray.move(copy.id, by: 1) }
        Divider()
        Button("Save") { Task { await saveCopies([copy]) } }
        Button("Discard", role: .destructive) { tray.discard([copy.id]) }
    }

    // MARK: - What the selection can do

    private var actions: some View {
        let chosen = tray.copies.filter { tray.selection.contains($0.id) }
        return VStack(alignment: .leading, spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    if chosen.count == 1, canSend(.multiCrop) {
                        ToolIcon(label: "Multi Crop again", symbol: "crop", key: "⌥⌘C") { send(chosen, to: .multiCrop) }
                            .keyboardShortcut("c", modifiers: [.command, .option])
                    }
                    if canSend(.glue), chosen.count >= (tool == .glue ? 1 : 2) {
                        ToolIcon(label: tool == .glue ? "Add to Glue" : "Glue these", symbol: "rectangle.split.2x1.fill", key: "⌥⌘G") { send(chosen, to: .glue) }
                            .keyboardShortcut("g", modifiers: [.command, .option])
                    }
                    #if os(iOS)
                    if chosen.count == 1, canSend(.antiCrop) {
                        ToolIcon(label: "Anti-Crop", symbol: "rectangle.split.2x1") { send(chosen, to: .antiCrop) }
                    }
                    #endif
                    if let one = tray.single {
                        Divider().frame(height: 24).padding(.horizontal, 4)
                        ToolIcon(label: "Step back", symbol: "chevron.backward.circle", key: "⌥⌘←") { tray.stepBack(one.id) }
                            .disabled(!one.canStepBack)
                            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                        ToolIcon(label: "Step forward", symbol: "chevron.forward.circle", key: "⌥⌘→") { tray.stepForward(one.id) }
                            .disabled(!one.canStepForward)
                            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                        ToolIcon(label: "Start again from the original", symbol: "arrow.counterclockwise", key: "⌥⌘O") { tray.startAgain(one.id) }
                            .disabled(!one.canStartAgain)
                            .keyboardShortcut("o", modifiers: [.command, .option])
                        ToolIcon(label: "Move earlier", symbol: "arrow.left.to.line") { tray.move(one.id, by: -1) }
                        ToolIcon(label: "Move later", symbol: "arrow.right.to.line") { tray.move(one.id, by: 1) }
                    }
                }
            }
            if let one = tray.single {
                Text("\(one.historyLine) · \(one.step.width) × \(one.step.height)")
                    .font(.small).foregroundStyle(Theme.table.muted).lineLimit(1).truncationMode(.head)
            }
        }
    }

    /// The tool showing takes its own; another tool needs a way to open it.
    private func canSend(_ target: WorkingTool) -> Bool {
        if target == tool { return take != nil }
        #if os(macOS)
        if target == .antiCrop { return false }
        #endif
        return openTool != nil
    }

    private func send(_ copies: [WorkingCopy], to target: WorkingTool) {
        if target == tool, let take {
            take(copies)
        } else if let openTool {
            tray.send(copies.map(\.id), to: target)
            openTool(target)
        }
        tray.selection = []
    }

    // MARK: - Saving

    private func saveChosen() {
        let chosen = tray.chosen
        Task { await saveCopies(chosen) }
    }

    private func saveCopies(_ copies: [WorkingCopy]) async {
        let ids = copies.map(\.id)
        switch save {
        case .photos:
            await tray.save(ids, to: .photos)
        case .beside(let folder):
            let urls = await tray.save(ids, to: .folder(folder))
            if !urls.isEmpty { onSaved?(urls, "Saved \(urls.count) working cop\(urls.count == 1 ? "y" : "ies") beside the photos") }
        case .chooseFolder:
            #if os(macOS)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Save Here"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let urls = await tray.save(ids, to: .folder(folder))
            if !urls.isEmpty { onSaved?(urls, "Saved \(urls.count) to \(folder.lastPathComponent)") }
            #endif
        }
    }

    #if os(iOS)
    private func saveToFiles() {
        let ids = tray.chosen.map(\.id)
        Task {
            do {
                let ready = try await tray.prepare(ids)
                moving = (ready.folder, ready.files, Set(ids))
                showingMover = true
            } catch {
                tray.notice = error.localizedDescription
            }
        }
    }
    #endif
}
