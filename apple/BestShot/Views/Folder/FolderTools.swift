#if os(macOS)
import SwiftUI

// Folders' way into Glue and Multi Crop: the icons in the top bar, the bar
// that shows what's chosen, and the sheet the editor opens in. New files go
// beside the photos; the folder is scanned again to show them.

/// An icon in Folders' top bar: 44 pt, a label, and the key as a tooltip.
struct FolderToolButton: View {
    let label: String
    let symbol: String
    let key: String
    let palette: Theme.Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.ink)
        .help("\(label) (\(key))")
        .accessibilityLabel(label)
    }
}

/// Along the bottom of the grid while photos are chosen.
struct FolderSelectionBar: View {
    @Bindable var session: FolderCullSession

    var body: some View {
        HStack(spacing: Theme.Space.actions) {
            Text("\(session.selection.count) selected").font(.mono(13, medium: true))
            Spacer()
            FolderToolButton(label: "Glue", symbol: "rectangle.split.2x1.fill", key: "⌥⌘G", palette: Theme.table) { session.openGlue() }
                .disabled(session.selection.count < 2)
            Button("Clear") { session.clearSelection() }.buttonStyle(.text)
        }
        .padding(.horizontal, Theme.Space.screen)
        .padding(.vertical, 4)
        .background(Theme.table.background)
        .overlay(alignment: .top) { HairlineRule() }
    }
}

/// The editor over the folder. Make and Glue put working copies in the tray;
/// Save writes them beside the photos. The tray can send a copy on to the
/// other tool here, so one sheet goes from Multi Crop to Glue and back.
struct FolderToolSheet: View {
    let session: FolderCullSession
    let request: FolderCullSession.ToolRequest
    @Environment(\.dismiss) private var dismiss
    /// The tool showing: the one asked for, until the tray sends a copy to another.
    @State private var kind: FolderCullSession.ToolRequest.Kind?
    /// Once switched, the tool starts from the tray, not the photos first chosen.
    @State private var switched = false

    private var showing: FolderCullSession.ToolRequest.Kind { kind ?? request.kind }
    private var root: URL { request.root ?? request.folder }

    var body: some View {
        Group {
            switch showing {
            case .multiCrop:
                MultiCropView(initial: switched ? nil : request.urls.first, beside: request.folder,
                              keywords: switched ? [] : request.keywords.first ?? [],
                              onMade: made, onClose: { dismiss() }, onSaved: saved, saveRoot: root)
            case .glue:
                GlueView(initial: switched ? [] : request.urls, beside: request.folder, keywords: switched ? [] : request.keywords,
                         onMade: made, onClose: { dismiss() }, onSaved: saved, saveRoot: root)
            case .tray:
                FolderTraySheet(root: root, onSaved: saved, close: { dismiss() })
            }
        }
        .id(showing)
        .environment(\.openTool, OpenToolAction { tool in
            switch tool {
            case .multiCrop: switchTo(.multiCrop)
            case .glue: switchTo(.glue)
            case .antiCrop, .original: break
            }
        })
        .frame(minWidth: 960, idealWidth: 1200, minHeight: 680, idealHeight: 860)
    }

    private func switchTo(_ new: FolderCullSession.ToolRequest.Kind) {
        switched = true
        kind = new
    }

    /// The one step of before (Make Beside, Glue Beside): written beside the photos.
    private func made(_ urls: [URL], _ text: String) {
        session.madeFiles(urls, text, showFirst: showing == .glue)
        // Glue closes and the new photo shows; Multi Crop's source stays current.
        dismiss()
    }

    /// Working copies saved beside the photos: scanned in, with Undo; the sheet stays.
    private func saved(_ urls: [URL], _ text: String) {
        session.madeFiles(urls, text)
    }
}

/// ⌥⌘V in Folders: the working copies on their own, to save beside the
/// photos, discard, or send to Multi Crop or Glue.
struct FolderTraySheet: View {
    let root: URL
    let onSaved: ([URL], String) -> Void
    let close: () -> Void
    @State private var tray = WorkingCopies.shared

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(eyebrow: "Folders", title: "Working Copies", status: tray.isEmpty ? nil : tray.summary)
            if tray.isEmpty && !tray.canUndoDiscard {
                EmptyState("No Working Copies",
                           message: "Multi Crop (⌥⌘C) and Glue (⌥⌘G) put what they make here, to work on again before anything is saved.")
                    .frame(maxHeight: .infinity)
            } else {
                Spacer()
                FormNote("Select copies to send them to Multi Crop (⌥⌘C) or Glue (⌥⌘G). Save (⌥⌘S) writes them beside the photos; Discard (⌥⌘⌫) has Undo (⌥⌘Z).")
                    .padding(.horizontal, Theme.Space.screen)
                Spacer()
            }
            WorkingCopyTray(tool: nil, save: .beside(root), onSaved: onSaved)
            BottomBar {
                HStack {
                    Spacer()
                    Button("Done", action: close).buttonStyle(.pill).keyboardShortcut(.cancelAction)
                }
            }
        }
        .tableSurfaceList()
        .onAppear { tray.expanded = true }
    }
}
#endif
