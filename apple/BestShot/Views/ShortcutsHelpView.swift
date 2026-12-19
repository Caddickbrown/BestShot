import SwiftUI

/// Keyboard-shortcut reference, mirroring the web app's "?" help overlay.
/// Most relevant on Mac and iPad with a hardware keyboard.
struct ShortcutsHelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let shortcuts: [(String, String)] = [
        ("← / →", "Navigate media in the viewer"),
        ("Esc or ⌘.", "Close what's on top, step back, then the main menu"),
        ("Esc or ⌘.", "Leave a field, keeping its text"),
        ("P", "Toggle slideshow"),
        ("1 or ←", "Pick left (comparison mode)"),
        ("2 or →", "Pick right (comparison mode)"),
        ("Space", "Skip / Tie (comparison mode)"),
        ("Double-tap", "Zoom an image in the viewer"),
        ("1-5 / 0", "Folders: set stars / clear them"),
        ("6 7 8 9", "Folders: red, yellow, green, blue; again to clear"),
        ("K", "Folders: keywords"),
        ("⌘⌫", "Folders: Trash all red"),
        ("⇧⌘S", "Triage: share the photo (on a monitor, copy it)"),
        ("G / X", "Triage: the whole set / Done"),
        ("?", "On a monitor: every key that works there"),
    ]

    var body: some View {
        NavigationStack {
            List {
                TableSection("Keyboard Shortcuts") {
                    ForEach(shortcuts, id: \.1) { key, action in
                        HStack {
                            // Keys in ink, as the monitor's hint bar sets them.
                            Text(key)
                                .font(.mono(14, medium: true))
                                .foregroundStyle(Theme.table.ink)
                            Spacer()
                            Text(action)
                                .font(.note)
                                .foregroundStyle(Theme.table.muted)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            .tableForm()
            .navigationTitle("Help")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 360, minHeight: 420)
        .escapeScreen { dismiss() }
    }
}
