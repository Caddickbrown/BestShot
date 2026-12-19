import SwiftUI
import Photos

/// The active triage screen. Presents a focus card (swipe Keep/Delete, icons for
/// the rest) that you can spread two fingers on to look closer, or pinch together
/// to see the whole session gallery, then tap a tile to go back in. Finishing
/// commits the batch deletion.
struct TriageView: View {
    @Bindable var session: TriageSession
    let onFinish: () -> Void
    /// Back to the start screen without finishing.
    let onLeave: () -> Void

    @State private var showGallery = false
    @State private var showSummary = false
    @State private var commands = AppCommands.shared
    @State private var keyboard = KeyboardPresence.shared
    /// Getting the photo's file ready (it may come from iCloud).
    @State private var preparingShare = false
    /// The photo just shared, for the one-tap "Mark to delete" under it. Never a decision by itself.
    @State private var sharedID: String?
    @State private var shareProblem: String?
    /// Where the share sheet points from: the Share button, in the window.
    @State private var shareAnchor: CGRect = .zero
    /// The share sheet is up: Esc closes it, and the bar's keys wait.
    @State private var shareUp = false

    var body: some View {
        VStack(spacing: 0) {
            header
            content
            if !showGallery {
                if let asset = session.current {
                    if sharedID == asset.localIdentifier && session.decision(for: asset) != .deleted { sharedNudge }
                    labels(asset)
                }
                controls
            }
        }
        .background { triageKeys }
        .viewfinder()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .sheet(isPresented: $showSummary) {
            TriageSummaryView(session: session, onCommit: onFinish, onKeepGoing: { showSummary = false })
        }
        .alert("Couldn't share", isPresented: Binding(get: { shareProblem != nil }, set: { if !$0 { shareProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareProblem ?? "")
        }
        .onChange(of: session.isComplete) { _, complete in
            if complete { showSummary = true }
        }
        // The ⌘K menu's Grid, Finish and Share, as the bar up top has them.
        .onChange(of: showGallery, initial: true) { _, shown in commands.triageGrid = shown }
        .onDisappear { commands.triageGrid = false }
        .onChange(of: commands.request?.id) { _, _ in
            switch commands.request?.command {
            case .grid?: Theme.Motion.run(Theme.Motion.settle) { showGallery.toggle() }
            case .finishTriage?: showSummary = true
            case .sharePhoto?: share()
            default: break
            }
        }
        // Esc closes the share sheet first, sharing nothing.
        .escapeCloses(when: shareUp) {
            PhotoShare.dismiss()
            shareUp = false
        }
        .escapeCloses {
            if showGallery {
                Theme.Motion.run(Theme.Motion.settle) { showGallery = false }
            } else {
                onLeave()
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if showGallery {
            TriageGalleryView(session: session) { index in
                session.focus(on: index)
                Theme.Motion.run(Theme.Motion.settle) { showGallery = false }
            }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        } else if let asset = session.current {
            TriageCardView(
                asset: asset,
                isFavourited: session.isFavourited(asset),
                onKeep: { Theme.Motion.run(Theme.Motion.snap) { session.keep() } },
                onDelete: { Theme.Motion.run(Theme.Motion.snap) { session.delete() } },
                onGrid: { Theme.Motion.run(Theme.Motion.settle) { showGallery = true } }
            )
            .id(asset.localIdentifier)
            .padding(12)
            .transition(.opacity)
        } else {
            EmptyState("All done", palette: Theme.viewfinder)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 16) {
            Button { onLeave() } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Leave Triage")

            VStack(spacing: 4) {
                ProgressLine(value: session.progress, palette: Theme.viewfinder)
                HStack(spacing: 12) {
                    tally(.keep, session.keptCount, Theme.viewfinder.ink)
                    tally(.bin, session.deleteCount, Theme.viewfinder.accent)
                    tally(.favourite, session.favouriteCount, Theme.viewfinder.muted)
                    Spacer()
                    Text("\(min(session.index + 1, session.assets.count)) / \(session.assets.count)")
                        .font(.small)
                        .foregroundStyle(Theme.viewfinder.muted)
                }
                if !session.tags.isEmpty {
                    // What a keep adds, so it's never a surprise.
                    Label(session.tags.joined(separator: " · "), systemImage: "tag")
                        .font(.small)
                        .foregroundStyle(Theme.viewfinder.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("Keeping tags: \(session.tags.joined(separator: ", "))")
                }
            }

            shareButton
            moreMenu
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .foregroundStyle(Theme.viewfinder.ink)
        .background(Color.black)
        .overlay(alignment: .bottom) { HairlineRule(palette: Theme.viewfinder) }
    }

    /// Share: the photo on screen, through the system's share sheet. Nothing is
    /// decided by it; Mark to delete is offered after, one tap, never on its own.
    private var shareButton: some View {
        Button { share() } label: {
            ZStack {
                if preparingShare {
                    ProgressView().tint(Theme.viewfinder.ink)
                } else {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .disabled(showGallery || session.current == nil || preparingShare)
        .accessibilityIdentifier("triage.share")
        .accessibilityLabel("Share")
        .accessibilityHint("Shares this photo. It stays as it is in Triage.")
        .help("Share (\(Self.shareKey))")
        .background {
            GeometryReader { g in
                Color.clear
                    .onAppear { shareAnchor = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, frame in shareAnchor = frame }
            }
        }
    }

    /// ⋯: what the bar's grid, flag and ⌘ buttons did, with their keys.
    private var moreMenu: some View {
        Menu {
            Button {
                Theme.Motion.run(Theme.Motion.settle) { showGallery.toggle() }
            } label: {
                menuLabel(showGallery ? "Back to the photo" : "See the whole set",
                          symbol: showGallery ? "rectangle.portrait" : "square.grid.2x2", key: "G")
            }
            .accessibilityIdentifier("triage.more.grid")
            Button { showSummary = true } label: {
                menuLabel(TriageControl.done.title, symbol: TriageControl.done.symbol, key: "X")
            }
            .accessibilityIdentifier("triage.more.done")
            #if os(iOS)
            Divider()
            // The bar is hidden here, so its own ⋯ menu is too: Commands is in this one.
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { CommandRoute.presentMenu() }
            } label: {
                menuLabel("Commands", symbol: "command", key: "⌘K")
            }
            .accessibilityIdentifier("triage.more.commands")
            #endif
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .fixedSize()
        #endif
        .accessibilityIdentifier("triage.more")
        .accessibilityLabel("More")
        .help("More")
    }

    /// A menu row: its words and icon, and its key under them while a keyboard is there.
    @ViewBuilder
    private func menuLabel(_ title: String, symbol: String, key: String) -> some View {
        #if os(macOS)
        // A Mac menu row is one line: the key after the words, as the menu bar's are.
        Label { Text(title) + Text("    \(key)").foregroundStyle(.secondary) } icon: { Image(systemName: symbol) }
        #else
        if keyboard.isConnected {
            Text(title)
            Text(key)
            Image(systemName: symbol)
        } else {
            Label(title, systemImage: symbol)
        }
        #endif
    }

    static let shareKey = "⇧⌘S"

    /// The bar's keys, for an iPad's keyboard and the Mac: G and X as on the monitor,
    /// ⇧⌘S to share. With a monitor up, the keyboard is the monitor's, and it has its own.
    @ViewBuilder
    private var triageKeys: some View {
        if keysHere && !showSummary && !shareUp {
            ZStack {
                Button("") { share() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("") { Theme.Motion.run(Theme.Motion.settle) { showGallery.toggle() } }
                    .keyboardShortcut("g", modifiers: [])
                Button("") { showSummary = true }.keyboardShortcut("x", modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    /// After a share went through: Mark to delete, one tap, in the decision row's own red.
    private var sharedNudge: some View {
        HStack(spacing: 12) {
            Label("Shared", systemImage: "checkmark.circle")
                .font(.small)
                .foregroundStyle(Theme.viewfinder.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Theme.Motion.run(Theme.Motion.snap) { session.delete() }
            } label: {
                Label("Mark to delete", systemImage: TriageControl.bin.symbol)
                    .font(.small)
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("triage.shared.delete")
            .accessibilityHint("Marks it to delete when you finish. Undo takes it back.")
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .transition(.opacity)
    }

    /// Gets the photo's own file (and a Live Photo's movie) and offers it to the share sheet.
    private func share() {
        guard !preparingShare, !showGallery, let asset = session.current else { return }
        preparingShare = true
        Task {
            do {
                let urls = try await PhotoShare.files(for: asset)
                preparingShare = false
                shareUp = true
                PhotoShare.present(urls, from: shareAnchor) { shared in
                    shareUp = false
                    if shared { Theme.Motion.run(Theme.Motion.settle) { sharedID = asset.localIdentifier } }
                }
            } catch {
                preparingShare = false
                shareProblem = error.localizedDescription
            }
        }
    }

    private func tally(_ control: TriageControl, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: control.symbol).font(.system(size: 10, weight: .semibold))
            Text("\(count)").font(.eyebrow)
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(control.title): \(count)")
    }

    // MARK: - Controls

    private var controls: some View {
        let favourite = session.current.map(session.isFavourited) == true
        return HStack(spacing: 0) {
            ForEach(TriageControl.bar, id: \.self) { control in
                Button { run(control) } label: {
                    icon(control, isOn: control == .favourite && favourite)
                }
                .buttonStyle(.plain)
                .disabled(control == .undo && !session.canUndo)
                .accessibilityLabel(control.title(isOn: favourite))
                .help(control.title(isOn: favourite))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .overlay(alignment: .top) { HairlineRule(palette: Theme.viewfinder) }
    }

    // MARK: - Stars and colour labels

    /// Stars and colours, as in Folders and on the monitor, in the marks they
    /// share. A colour stays on the photo, so pressing it again clears it; green
    /// keeps, yellow skips, red marks it for deleting. Keys 1-5, 0 and 6-9 too.
    private func labels(_ asset: PHAsset) -> some View {
        let rating: Int = session.mark(for: asset).rating
        let shown: LabelColour? = session.shownColour(for: asset)
        return HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { (n: Int) in
                starButton(n, rating: rating)
            }
            // 0 clears the stars, as in Folders.
            Button { session.rate(0) } label: { EmptyView() }
                .modifier(LabelKey(key: "0", on: keysHere))
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            ForEach(LabelColour.allCases) { (colour: LabelColour) in
                colourButton(colour, on: shown == colour)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    private func starButton(_ n: Int, rating: Int) -> some View {
        let filled: Bool = n <= rating
        let tint: Color = filled ? Theme.viewfinder.ink : Theme.viewfinder.muted
        return Button { session.rate(rating == n ? 0 : n) } label: {
            Image(systemName: filled ? "star.fill" : "star")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 30, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(LabelKey(key: String(n), on: keysHere))
        .accessibilityLabel(n == 1 ? "1 star" : "\(n) stars")
        .accessibilityAddTraits(n == rating ? .isSelected : [])
    }

    private func colourButton(_ colour: LabelColour, on: Bool) -> some View {
        let name: String = LabelStore.shared.name(colour)
        let size: CGFloat = on ? 22 : 16
        let keyHint: String = colour.key.map { " (\($0))" } ?? ""
        return Button { Theme.Motion.run(Theme.Motion.snap) { session.toggleColour(colour) } } label: {
            Circle()
                .fill(Theme.label(colour))
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(Theme.viewfinder.ink, lineWidth: on ? 2 : 0))
                .frame(width: 34, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(LabelKey(key: colour.key, on: keysHere))
        .accessibilityLabel(name)
        .accessibilityHint(on ? "Takes the colour off" : colour.triageHint)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(name + keyHint)
    }

    /// With a monitor up, the keyboard is the monitor's: its own keys set these there.
    private var keysHere: Bool {
        #if os(iOS)
        MonitorDisplay.shared.desk?.isConnected != true
        #else
        true
        #endif
    }

    /// Keep is the one filled: it's what you'll press most.
    private func icon(_ control: TriageControl, isOn: Bool) -> some View {
        let inked = control == .keep
        return Image(systemName: control.symbol(isOn: isOn))
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(inked ? Theme.viewfinder.accentInk
                             : control == .bin || isOn ? Theme.viewfinder.accent : Theme.viewfinder.ink)
            .opacity(control == .undo && !session.canUndo ? 0.35 : 1)
            .frame(width: 52, height: 52)
            .background(inked ? Theme.viewfinder.ink : .clear, in: Circle())
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
    }

    private func run(_ control: TriageControl) {
        switch control {
        case .bin: Theme.Motion.run(Theme.Motion.snap) { session.delete() }
        case .keep: Theme.Motion.run(Theme.Motion.snap) { session.keep() }
        case .undo: session.undo()
        case .skip: session.skip()
        case .favourite: session.toggleFavourite()
        case .done: showSummary = true
        }
    }
}

/// A label's digit, where it has one (purple has none).
private struct LabelKey: ViewModifier {
    let key: String?
    let on: Bool

    func body(content: Content) -> some View {
        if on, let key, let character = key.first {
            content.keyboardShortcut(KeyEquivalent(character), modifiers: [])
        } else {
            content
        }
    }
}

private extension LabelColour {
    var triageHint: String {
        switch decision {
        case .kept: return "Keeps the photo"
        case .skipped: return "Maybe: it comes round again"
        case .deleted: return "Marks the photo to delete"
        case .undecided: return "A label only"
        }
    }
}
