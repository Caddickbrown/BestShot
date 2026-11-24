import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Multi Crop's cut pieces, under the scan: "Pieces to export (3)". Tap to
/// select; Export sends the selected ones (or all) to Photos, a folder on the
/// Mac, or beside the scan in Folders, in the order they were cut. Remove
/// drops a piece (Bring Back undoes that). Kept on disk until exported, so a
/// crash or app switch loses nothing.
struct MultiCropPieces: View {
    /// Folders: exported beside the scan, in this folder.
    var beside: URL?
    /// Folders: told about the exported files, to scan them in.
    var onExported: (([URL], String) -> Void)?

    @State private var pieces = WorkingCopies.shared
    @State private var confirmingRemoveAll = false
    #if os(iOS)
    @State private var moving: (folder: URL, files: [URL], ids: Set<UUID>)?
    @State private var showingMover = false
    #endif

    var body: some View {
        if !pieces.isEmpty || pieces.canUndoDiscard {
            VStack(alignment: .leading, spacing: 4) {
                header
                if !pieces.isEmpty { strip }
                if let notice = pieces.notice { FormNote(notice) }
            }
            .padding(.horizontal, Theme.Space.screen)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.table.background)
            .overlay(alignment: .top) { HairlineRule() }
            .confirmationDialog("Remove all \(pieces.copies.count) pieces?", isPresented: $confirmingRemoveAll) {
                Button("Remove All", role: .destructive) { pieces.discard(Set(pieces.copies.map(\.id))) }
            } message: {
                Text("They haven't been exported. Bring Back undoes this.")
            }
            #if os(iOS)
            .fileMover(isPresented: $showingMover, files: moving?.files ?? []) { result in
                guard let moving else { return }
                if case .success = result {
                    pieces.finish(saved: moving.ids)
                    pieces.notice = "Exported \(moving.ids.count) to Files."
                }
                try? FileManager.default.removeItem(at: moving.folder)
                self.moving = nil
            }
            #endif
        }
    }

    private var header: some View {
        HStack(spacing: Theme.Space.actions) {
            Text(pieces.summary).font(.note).foregroundStyle(Theme.table.muted).monospacedDigit()
            Spacer(minLength: 4)
            if pieces.canUndoDiscard {
                Button("Bring Back") { pieces.undoDiscard() }.buttonStyle(.text)
            }
            if !pieces.isEmpty {
                Button(pieces.selection.isEmpty ? "Remove All…" : "Remove \(pieces.selection.count)") {
                    if pieces.selection.isEmpty { confirmingRemoveAll = true } else { pieces.discard(pieces.selection) }
                }
                .buttonStyle(.text)
                #if os(iOS)
                Menu {
                    Button("Export to Files…") { exportToFiles() }
                    Button(pieces.selection.isEmpty ? "Select All" : "Select None") {
                        pieces.selection = pieces.selection.isEmpty ? Set(pieces.copies.map(\.id)) : []
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More export options")
                #endif
                Button(exportTitle) { export() }
                    .buttonStyle(.pill)
                    .disabled(pieces.saving)
                    .keyboardShortcut("s", modifiers: [.command])
                    .help("\(exportHelp) (⌘S)")
            }
        }
    }

    private var exportTitle: String {
        if pieces.saving { return "Exporting…" }
        let what = pieces.selection.isEmpty ? (pieces.copies.count == 1 ? "" : " All") : " \(pieces.selection.count)"
        #if os(macOS)
        return beside == nil ? "Export\(what)…" : "Export\(what)"
        #else
        return "Export\(what)"
        #endif
    }
    private var exportHelp: String {
        if beside != nil { return "Export beside the scan" }
        #if os(macOS)
        return "Export to a folder"
        #else
        return "Export to Photos"
        #endif
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pieces.copies) { piece in tile(piece) }
            }
            .padding(.vertical, 2)
        }
    }

    private func tile(_ piece: WorkingCopy) -> some View {
        let selected = pieces.selection.contains(piece.id)
        return Button { pieces.toggle(piece.id) } label: {
            VStack(spacing: 2) {
                Group {
                    if let image = pieces.thumbnail(piece) {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else {
                        Rectangle().fill(Theme.table.tile)
                    }
                }
                .frame(width: 64, height: 56)
                .background(Theme.table.tile)
                .overlay { Rectangle().stroke(selected ? Theme.table.accent : Theme.table.rule, lineWidth: selected ? 3 : 1) }
                Text(piece.name).font(.small).lineLimit(1).truncationMode(.middle).frame(width: 64)
                    .foregroundStyle(selected ? Theme.table.accent : Theme.table.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(piece.name) · \(piece.step.width) × \(piece.step.height)")
        .accessibilityLabel(piece.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Export") { Task { await export([piece]) } }
            Button("Remove", role: .destructive) { pieces.discard([piece.id]) }
        }
    }

    private func export() {
        let chosen = pieces.chosen
        Task { await export(chosen) }
    }

    private func export(_ chosen: [WorkingCopy]) async {
        let ids = chosen.map(\.id)
        if let beside {
            let urls = await pieces.save(ids, to: .folder(beside))
            if !urls.isEmpty { onExported?(urls, "Exported \(urls.count) piece\(urls.count == 1 ? "" : "s") beside the scan") }
            return
        }
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        await pieces.save(ids, to: .folder(folder))
        #else
        await pieces.save(ids, to: .photos)
        #endif
    }

    #if os(iOS)
    private func exportToFiles() {
        let ids = pieces.chosen.map(\.id)
        Task {
            do {
                let ready = try await pieces.prepare(ids)
                moving = (ready.folder, ready.files, Set(ids))
                showingMover = true
            } catch {
                pieces.notice = error.localizedDescription
            }
        }
    }
    #endif
}
