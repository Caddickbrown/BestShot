import SwiftUI
import SwiftData

/// Top-level navigation. A sidebar lists projects plus an "All Media" entry;
/// the detail pane shows the selected project's gallery. Adapts to a stack on
/// iPhone and a split view on iPad / Mac automatically.
struct RootView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Project.sortIndex), SortDescriptor(\Project.createdAt)])
    private var projects: [Project]

    /// Nothing chosen: the app opens on its main menu, the sidebar.
    @State private var selection: SidebarSelection?
    @State private var showingNewProject = false
    @State private var showingSettings = false
    @State private var showingWhatsNew = false
    @State private var escapes = EscapeStack()
    /// On a phone, which column is showing. The menu, the sidebar, is home.
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    /// On an iPad, the menu stays in sight beside what's open.
    @State private var columns = NavigationSplitViewVisibility.all
    // Kept here so Esc can close their sheets without losing what's typed.
    @State private var projectName = ""
    @State private var projectDescription = ""
    @State private var labelDrafts: [LabelColour: String] = [:]
    // A project being renamed or deleted, from the menu or its own screen.
    @State private var renaming: Project?
    @State private var newName = ""
    @State private var deleting: Project?
    @State private var projectProblem: String?
    /// The ⌘K menu's requests and what the screens tell it.
    @State private var commands = AppCommands.shared
    /// Re-taps of the place already open (GUIDE, 19 Nov): the pane beside the
    /// sidebar scrolls back to its top. Only beside it: on a phone the menu is a
    /// screen of its own, and a row tapped there opens the place.
    @State private var reselects = TabReselect<SidebarSelection>()
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    enum SidebarSelection: Hashable {
        case triage
        case organise
        case rank
        case folders
        case allMedia
        case joinVideos
        case antiCrop
        case glue
        case multiCrop
        case looks
        case project(UUID)
    }

    // Built in stages (split view, sheets, alerts, commands) so each part
    // type-checks on its own; one long chain was too slow for CI's compiler.
    var body: some View {
        withCommands(withAlerts(withSheets(splitView)))
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            sidebar
        } detail: {
            detailView
                .environment(\.showRank, ShowRankAction { selection = .rank })
                .environment(\.reselectSignal, selection.map { reselects.signal($0) } ?? 0)
                #if os(iOS)
                .toolbar {
                    // In the bar's ⋯ menu. A project has its own Options menu, with Commands in it.
                    if commandsInBar {
                        ToolbarItem(placement: .secondaryAction) { CommandsMenuItem() }
                    }
                }
                #endif
        }
    }

    private var sidebar: some View {
        List(selection: $selection.reselecting { place in
            if let place, sizeClass != .compact { reselects.tapped(place, current: place) }
        }) {
            MenuSection("Review") {
                menuRow("Triage", Theme.Symbol.triage, .triage)
                menuRow("Organise", Theme.Symbol.organise, .organise)
                menuRow("Rank", Theme.Symbol.rank, .rank)
            }
            #if os(macOS)
            MenuSection("Folders") {
                menuRow("Cull a folder", Theme.Symbol.folders, .folders)
            }
            #endif
            MenuSection("Tools") {
                #if os(iOS)
                // iPhone and iPad only for now: the Mac and the other apps don't have them.
                menuRow("Join Videos", Theme.Symbol.joinVideos, .joinVideos)
                menuRow("Anti-Crop", Theme.Symbol.antiCrop, .antiCrop)
                #endif
                // On the Mac: Glue, Multi Crop and Looks on any files (Folders has them on its photos too).
                menuRow("Glue", Theme.Symbol.glue, .glue)
                menuRow("Multi Crop", Theme.Symbol.multiCrop, .multiCrop)
                menuRow("Looks", Theme.Symbol.looks, .looks)
            }
            MenuSection("Library") {
                menuRow("All Media", Theme.Symbol.allMedia, .allMedia)
            }
            MenuSection("Projects") {
                if projects.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        FormNote("Nothing here yet. A project is a set of photos you import to rank together, apart from your library.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Project") { showingNewProject = true }
                            .buttonStyle(.text)
                    }
                    .padding(.vertical, 6)
                    .menuRowBackground(selected: false)
                }
                ForEach(projects) { project in
                    projectRow(project)
                }
            }
        }
        .accessibilityIdentifier("main-menu")
        #if os(iOS)
        // Plain rows on the table, small labels over each group: no cards.
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 44)
        #endif
        .tableSurfaceList()
        // The mark and the name head the menu, as a screen's header heads it.
        .safeAreaInset(edge: .top, spacing: 0) { BrandHeader(besidePane: besidePane) }
        #if os(macOS)
        // Wide enough for the name on one line: narrower, the Mac stacked
        // "BestShot" a letter per line and cut the rows short (18 Nov run).
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        #else
        // An iPad's sidebar, not a phone's list stretched across a third of
        // the screen (Dan, 6 Dec: it was 540pt wide with tall rows).
        // At the largest text sizes it widens, so a name never breaks mid-word.
        .navigationSplitViewColumnWidth(min: 280, ideal: typeSize.isAccessibilitySize ? 440 : 320,
                                        max: typeSize.isAccessibilitySize ? 500 : 360)
        #endif
        .navigationTitle("BestShot")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { sidebarToolbar }
    }

    @ToolbarContentBuilder
    private var sidebarToolbar: some ToolbarContent {
        #if os(iOS)
        // On a phone the mark and the name sit centred in the bar's own row.
        // Beside an iPad's pane they have a row of their own under the bar
        // (BrandHeader), so the buttons here never squeeze them to "Be…".
        ToolbarItem(placement: .principal) {
            if !besidePane { BrandBarTitle() } else { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
        }
        #endif
        // Both in plain sight. A secondary item folds into the bar's own
        // overflow button, which put one More menu inside another.
        ToolbarItemGroup(placement: .primaryAction) {
            #if os(iOS)
            // The way into the command menu without a keyboard.
            Button {
                CommandRoute.presentMenu()
            } label: {
                Label("Commands", systemImage: "command")
            }
            #endif
            Button {
                showingSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            Button {
                showingNewProject = true
            } label: {
                Label("New Project", systemImage: "plus")
            }
        }
    }

    private func withSheets<V: View>(_ base: V) -> some View {
        base
            .sheet(isPresented: $showingNewProject) {
                NewProjectSheet(name: $projectName, description: $projectDescription) { name, description in
                    createProject(name: name, description: description)
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView(names: $labelDrafts) }
            .sheet(isPresented: $showingWhatsNew) { WhatsNewView() }
            .task {
                // Once after an update; never under XCTest.
                if WhatsNew.unseen && NSClassFromString("XCTestCase") == nil && !Self.screenshotRun { showingWhatsNew = true }
            }
            .sheet(item: $renaming) { project in
                TextPromptSheet(title: "Rename Project", placeholder: "Name", action: "Rename", text: $newName) {
                    ProjectLibrary.rename(project, to: newName, context: context)
                    newName = ""
                }
            }
    }

    private func withAlerts<V: View>(_ base: V) -> some View {
        base
            .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { project in
                Button("Delete Project", role: .destructive) { delete(project) }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: { project in
                Text(ProjectLibrary.removalMessage(for: project))
            }
            .alert("Couldn't delete the project", isPresented: Binding(
                get: { projectProblem != nil }, set: { if !$0 { projectProblem = nil } }
            ), presenting: projectProblem) { _ in
                Button("OK") { projectProblem = nil }
            } message: { Text($0) }
            .escapeCloses(when: deleting != nil) { deleting = nil }
            .escapeCloses(when: projectProblem != nil) { projectProblem = nil }
    }

    private func withCommands<V: View>(_ base: V) -> some View {
        base
            // Choosing a place in the menu opens it, on a phone too.
            .onChange(of: selection, initial: true) { _, new in
                if new != nil { compactColumn = .detail }
                commands.place = Self.place(new)
            }
            .onChange(of: commands.request?.id) { _, _ in
                if let command = commands.request?.command { carryOut(command) }
            }
            .alert("BestShot", isPresented: Binding(
                get: { commands.message != nil }, set: { if !$0 { commands.message = nil } }
            )) {
                Button("OK") { commands.message = nil }
            } message: { Text(commands.message ?? "") }
            .escapeCloses(when: commands.message != nil) { commands.message = nil }
            // Esc's last step is the main menu. A Triage session waits behind Resume.
            .escapeRoot(escapes) {
                selection = nil
                compactColumn = .sidebar
                columns = .all
            }
            .onAppear {
                commands.leaveSheet = { [escapes] in if escapes.hasSheet { escapes.press() } }
                #if os(macOS) && DEBUG
                // `BESTSHOT_FOLDER=<path>` opens Folders on that folder, for test runs.
                if FolderHomeView.launchFolder != nil { selection = .folders }
                #endif
                #if DEBUG
                // `BESTSHOT_LOOKS_DEMO=<preset>` opens Looks on a test photo, for screenshots.
                if LooksDemo.request != nil {
                    selection = .looks
                    compactColumn = .detail
                }
                #endif
            }
    }

    /// An iPad's or a Mac's menu, beside the open place. Read here, at the
    /// window: inside the sidebar's column the size class is always compact.
    private var besidePane: Bool {
        #if os(iOS)
        sizeClass != .compact
        #else
        true
        #endif
    }

    /// Every screen but a project's, which has Commands in its Options menu.
    private var commandsInBar: Bool {
        switch selection {
        case .project, nil: return false
        default: return true
        }
    }

    /// A screenshot run (a demo screen opened at launch): no What's New over it.
    private static var screenshotRun: Bool {
        #if DEBUG
        return LooksDemo.request != nil
        #else
        return false
        #endif
    }

    private static func place(_ selection: SidebarSelection?) -> AppCommands.Place {
        switch selection {
        case .triage: return .triage
        case .organise: return .organise
        case .rank: return .rank
        case .folders: return .folders
        case .allMedia: return .allMedia
        case .joinVideos: return .joinVideos
        case .antiCrop: return .antiCrop
        case .glue: return .glue
        case .multiCrop: return .multiCrop
        case .looks: return .looks
        case .project(let id): return .project(id)
        case nil: return .home
        }
    }

    /// A command from the ⌘K menu for the main menu: going somewhere, or a project.
    private func carryOut(_ command: BestShotCommand) {
        switch command {
        case .go(let section):
            switch section {
            case .triage: selection = .triage
            case .rank: selection = .rank
            case .organise: selection = .organise
            case .allMedia: selection = .allMedia
            case .projects:
                selection = nil
                compactColumn = .sidebar
            case .settings: showingSettings = true
            }
        case .project(let id): selection = .project(id)
        case .joinVideos: selection = .joinVideos
        case .antiCrop: selection = .antiCrop
        case .glue: selection = .glue
        case .multiCrop: selection = .multiCrop
        case .looks: selection = .looks
        case .newProject(let name): createProject(name: name, description: "")
        case .renameProject(let id, let name):
            if let project = projects.first(where: { $0.uuid == id }) { _ = ProjectLibrary.rename(project, to: name, context: context) }
        case .deleteProject(let id):
            // The same question as the menu's Delete: nothing goes without it.
            deleting = projects.first { $0.uuid == id }
        case .projectRemoved(let id):
            // Deleted from the monitor, which asked first: let go of it here.
            if selection == .project(id) {
                selection = nil
                compactColumn = .sidebar
            }
        default:
            break
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .triage:
            TriageHomeView()
        case .organise:
            OrganiseHomeView()
        case .rank:
            PhotosRankView()
        case .folders:
            #if os(macOS)
            FolderHomeView()
            #else
            EmptyView()
            #endif
        case .joinVideos:
            #if os(iOS)
            VideoJoinView()
            #else
            EmptyView()
            #endif
        case .antiCrop:
            #if os(iOS)
            AntiCropView()
            #else
            EmptyView()
            #endif
        case .glue:
            GlueView()
        case .multiCrop:
            MultiCropView()
        case .looks:
            LooksView()
        case .allMedia:
            AllMediaView()
        case .project(let id):
            if let project = projects.first(where: { $0.uuid == id }) {
                GalleryView(project: project,
                            onRename: { startRenaming(project) },
                            onDelete: { deleting = project })
                    .id(project.uuid)
            } else {
                EmptyState("Select a Project").tableSurface()
            }
        case nil:
            HomeDetailView()
        }
    }

    private func createProject(name: String, description: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let project = Project(
            name: trimmed,
            projectDescription: description,
            sortIndex: (projects.map(\.sortIndex).max() ?? 0) + 1
        )
        context.insert(project)
        try? context.save()
        selection = .project(project.uuid)
    }

    /// A project in the menu: tap to open; swipe or long-press to rename or delete.
    private func projectRow(_ project: Project) -> some View {
        ProjectRow(project: project, selected: besidePane && selection == .project(project.uuid))
            .contextMenu { projectMenu(project) }
            .swipeActions(edge: .trailing) {
                Button { deleting = project } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(Theme.table.accent)
                Button { startRenaming(project) } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .tint(Theme.table.muted)
            }
            .tag(SidebarSelection.project(project.uuid))
    }

    @ViewBuilder
    private func projectMenu(_ project: Project) -> some View {
        Button { selection = .project(project.uuid) } label: {
            Label("Open", systemImage: "folder")
        }
        Button { startRenaming(project) } label: {
            Label("Rename…", systemImage: "pencil")
        }
        Button(role: .destructive) { deleting = project } label: {
            Label("Delete Project…", systemImage: "trash")
        }
    }

    /// A place in the menu, marked when it's the one open beside it.
    private func menuRow(_ title: String, _ symbol: String, _ place: SidebarSelection) -> some View {
        MenuRow(title, systemImage: symbol, selected: besidePane && selection == place)
            .tag(place)
    }

    private func startRenaming(_ project: Project) {
        newName = project.name
        renaming = project
    }

    /// The project only: its photos move to Files, never deleted.
    private func delete(_ project: Project) {
        deleting = nil
        let id = project.uuid
        do {
            try ProjectLibrary.remove(project, context: context)
            if selection == .project(id) {
                selection = nil
                compactColumn = .sidebar
            }
        } catch {
            projectProblem = "Its photos couldn't be moved to Files, so it's been kept. \(error.localizedDescription)"
        }
    }
}

private struct ProjectRow: View {
    let project: Project
    var selected = false

    var body: some View {
        HStack(spacing: 12) {
            MenuIcon(Theme.Symbol.project, selected: selected)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(.menuRow).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(project.itemCount) item\(project.itemCount == 1 ? "" : "s")")
                    .font(.small)
                    .foregroundStyle(Theme.table.muted)
            }
        }
        .padding(.vertical, 2)
        .menuRowBackground(selected: selected)
    }
}

/// A heading in the main menu: Rank's small mono label.
private struct MenuSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        Section {
            content()
        } header: {
            SheetLabel(title)
        }
    }
}

/// A place in the main menu: a quiet outline icon and the name in mono.
private struct MenuRow: View {
    let title: String
    let systemImage: String
    var selected = false

    init(_ title: String, systemImage: String, selected: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.selected = selected
    }

    var body: some View {
        Label {
            Text(title).font(.menuRow).foregroundStyle(Theme.table.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        } icon: {
            MenuIcon(systemImage, selected: selected)
        }
        .menuRowBackground(selected: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The menu's icons: outlines only, one weight and one width, so a filled or
/// busier symbol never stands out from the rest.
private struct MenuIcon: View {
    let name: String
    var selected = false

    init(_ name: String, selected: Bool = false) {
        self.name = name
        self.selected = selected
    }

    var body: some View {
        Image(systemName: name)
            .symbolVariant(.none)
            .symbolRenderingMode(.monochrome)
            .font(.menuRow.weight(.regular))
            .imageScale(.medium)
            .foregroundStyle(selected ? Theme.table.accent : Theme.table.muted)
            .frame(width: 26)
    }
}

private struct MenuRowBackground: ViewModifier {
    /// Only ever true beside the pane (see `besidePane`).
    let selected: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        // Plain rows on the table. Beside an iPad's pane the open place has a
        // faint wash of the accent and its icon in red; on a phone the menu is
        // a screen of its own, so nothing is marked.
        content
            .listRowSeparator(.hidden)
            .listRowBackground(
                (selected ? Theme.table.accent.opacity(0.12) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .padding(.horizontal, 10)
            )
        #else
        content
        #endif
    }
}

private extension View {
    func menuRowBackground(selected: Bool) -> some View { modifier(MenuRowBackground(selected: selected)) }
}

private extension Font {
    /// A row in the main menu: Plex Mono a step up from `.row` on an iPad's
    /// sidebar, scaled with the text size like the rest.
    static var menuRow: Font {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .mono(16) : .row
        #else
        .row
        #endif
    }
}

/// Sheet for creating a project (name + optional description), mirroring the
/// web app's "Create project / Spin up" flow.
struct NewProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var name: String
    @Binding var description: String
    let onCreate: (String, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TableSection("Project") {
                    EscapingField(placeholder: "Name", text: $name)
                    #if os(iOS)
                    EscapingEditor(placeholder: "Description (optional)", text: $description)
                        .frame(minHeight: 70)
                    #else
                    TextField("Description (optional)", text: $description, axis: .vertical)
                        .lineLimit(2...4)
                    #endif
                }
            }
            .tableForm()
            .navigationTitle("New Project")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clear()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(name, description)
                        clear()
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(minWidth: 360, minHeight: 220)
        .escapeScreen { dismiss() }
    }

    private func clear() {
        name = ""
        description = ""
    }
}

/// Lets screens deep inside a mode (e.g. the Triage summary) jump to Rank.
struct ShowRankAction {
    var action: () -> Void = {}
    func callAsFunction() { action() }
    init(_ action: @escaping () -> Void = {}) { self.action = action }
}

/// How many times the open place's sidebar row has been tapped again. Its pane
/// scrolls to the top on each (`scrollsToTopOnReselect`, kit/swift/TabReselect.swift).
private struct ReselectSignalKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var reselectSignal: Int {
        get { self[ReselectSignalKey.self] }
        set { self[ReselectSignalKey.self] = newValue }
    }
}

/// The head of a pane's ScrollView, for a re-tap to scroll back to.
enum ScrollTop {
    static let id = "bestshot.scroll.top"
    static var anchor: some View { Color.clear.frame(height: 0).id(id).accessibilityHidden(true) }
}

private struct ShowRankKey: EnvironmentKey {
    static let defaultValue = ShowRankAction()
}

extension EnvironmentValues {
    var showRank: ShowRankAction {
        get { self[ShowRankKey.self] }
        set { self[ShowRankKey.self] = newValue }
    }
}

/// Beside the menu on an iPad or a Mac, before anything is chosen.
private struct HomeDetailView: View {
    var body: some View {
        VStack(spacing: 0) {
            BrandMark().frame(width: 88, height: 88)
            EmptyState("BestShot", message: message).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tableSurface()
    }

    private var message: String {
        #if os(iOS)
        "Triage to keep or delete, Rank to put the keepers in order, Organise to file them into albums. Tools join videos and cut bands out of photos."
        #else
        "Triage to keep or delete, Rank to put the keepers in order, Organise to file them into albums."
        #endif
    }
}
