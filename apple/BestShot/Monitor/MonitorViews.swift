import SwiftUI

/// Sizes come off the panel, so a desk monitor and a TV across the room both read.
struct MonitorMetrics {
    let text: CGFloat
    let title: CGFloat
    let caption: CGFloat
    let padding: CGFloat
    /// The photo's longest side in pixels, for asking Photos for the right size.
    let photoEdge: CGFloat

    init(size: CGSize, scale: Double, pixels: CGFloat) {
        let height = max(size.height, 320)
        text = min(34, max(12, height * 0.0175 * scale))
        title = text * 1.6
        caption = max(10, text * 0.8)
        // TVs overscan and monitors have bezels; keep well inside both.
        padding = max(20, min(size.width, size.height) * 0.03)
        photoEdge = max(size.width, size.height) * pixels
    }
}

/// What the monitor draws. Nothing here can be touched: the keys go through
/// `MonitorDesk`, and this only shows what it says.
struct MonitorRoot: View {
    let desk: MonitorDesk
    #if os(iOS)
    /// The ⌘K menu, drawn here while the monitor is showing things.
    @ObservedObject private var commands = BestShotCommandMenu.host
    #endif
    @Environment(\.displayScale) private var pixels
    @Environment(\.colorScheme) private var system
    @AppStorage(Appearance.key) private var appearance = Appearance.fallback

    var body: some View {
        GeometryReader { (geo: GeometryProxy) in
            screen(geo.size)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, scheme)
    }

    /// Dark while locked, paused or judging; otherwise the chosen look, or the system's.
    private var scheme: ColorScheme {
        let dark: Bool = desk.isLocked || desk.isPaused
        if dark || desk.isJudging { return .dark }
        let chosen: ColorScheme? = appearance.scheme
        return chosen ?? system
    }

    private func screen(_ size: CGSize) -> some View {
        let metrics: MonitorMetrics = MonitorMetrics(size: size, scale: desk.textScale, pixels: pixels)
        let palette: Theme.Palette = desk.isJudging ? Theme.viewfinder : Theme.table
        return VStack(spacing: 0) {
            // A photo, a list or a name only ever draw down the last branch.
            if desk.isLocked {
                MonitorNotice(title: "BestShot", line: "Unlock your \(DeviceName.name) and open BestShot to continue.",
                              palette: Theme.viewfinder, metrics: metrics)
            } else if desk.isPaused {
                MonitorNotice(title: "Paused", line: "esc or ⌥⌘P to resume", palette: Theme.viewfinder, metrics: metrics)
                MonitorHintBar(keys: desk.keys, palette: Theme.viewfinder, metrics: metrics)
            } else {
                MonitorScreen(desk: desk, palette: palette, metrics: metrics, size: size)
                    .overlay { MonitorOverlayView(desk: desk, palette: palette, metrics: metrics) }
                    .overlay(alignment: .bottom) { notices(metrics) }
                    .overlay { commandPanel(metrics) }
                if let hints = commandHints {
                    CommandHintBar(hints: hints, palette: palette, metrics: metrics)
                } else {
                    MonitorHintBar(keys: desk.keys, palette: palette, metrics: metrics)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(backdrop(palette).ignoresSafeArea())
        .onChange(of: metrics.photoEdge, initial: true) { _, edge in desk.photoEdge = edge }
    }

    private func backdrop(_ palette: Theme.Palette) -> Color {
        desk.isLocked || desk.isPaused ? .black : palette.background
    }

    /// Exactly the keys the menu takes while it's up.
    private var commandHints: [CommandHint]? {
        #if os(iOS)
        if commands.onMonitor, let menu = commands.menu { return menu.hints }
        #endif
        return nil
    }

    /// Results, Undo (⌘Z) and "Finish on the phone", over the bottom of the screen.
    @ViewBuilder
    private func notices(_ metrics: MonitorMetrics) -> some View {
        #if os(iOS)
        CommandNoticeStack(z: metrics.text / 17)
            .frame(maxWidth: metrics.text * 36)
            .padding(metrics.padding)
        #endif
    }

    @ViewBuilder
    private func commandPanel(_ metrics: MonitorMetrics) -> some View {
        #if os(iOS)
        if commands.onMonitor, let menu = commands.menu {
            ZStack(alignment: .top) {
                Color.black.opacity(0.55)
                CommandPanel(menu: menu, palette: Theme.viewfinder, text: metrics.text, caption: metrics.caption,
                             rowHeight: metrics.text * 2.4)
                    .frame(maxWidth: metrics.text * 44)
                    .padding(.top, metrics.padding * 2)
                    .padding(.horizontal, metrics.padding)
            }
            .environment(\.colorScheme, .dark)
        }
        #endif
    }
}

/// The menu's keys, in the hint bar's place, while it's open on the monitor.
private struct CommandHintBar: View {
    let hints: [CommandHint]
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        VStack(spacing: 0) {
            HairlineRule(palette: palette)
            FlowLayout(spacing: metrics.caption * 1.2) {
                ForEach(hints) { hint in
                    HStack(spacing: metrics.caption * 0.4) {
                        Text(hint.key).foregroundStyle(palette.ink)
                        Text(hint.label).foregroundStyle(palette.muted)
                    }
                    .font(.mono(metrics.caption))
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, metrics.padding)
            .padding(.vertical, metrics.caption * 0.6)
        }
    }
}

private struct MonitorNotice: View {
    let title: String
    let line: String
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        VStack(spacing: metrics.text * 0.6) {
            Text(title)
                .font(.heading(metrics.title * 1.6))
                .foregroundStyle(palette.ink)
            Text(line)
                .font(.mono(metrics.text))
                .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The hint bar. It draws `desk.keys`, the table `handle` runs from, so it can't
/// list a key that doesn't work or leave one out.
struct MonitorHintBar: View {
    let keys: [MonitorBinding]
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        VStack(spacing: 0) {
            HairlineRule(palette: palette)
            FlowLayout(spacing: metrics.caption * 1.2) {
                ForEach(keys) { key in
                    HStack(spacing: metrics.caption * 0.4) {
                        Text(key.keys).foregroundStyle(palette.ink)
                        Text(key.label).foregroundStyle(palette.muted)
                    }
                    .font(.mono(metrics.caption))
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, metrics.padding)
            .padding(.vertical, metrics.caption * 0.6)
        }
    }
}

private struct MonitorScreen: View {
    let desk: MonitorDesk
    let palette: Theme.Palette
    let metrics: MonitorMetrics
    let size: CGSize

    var body: some View {
        if let tool = ToolHolder.shared.open {
            MonitorToolScreen(tool: tool, palette: palette, metrics: metrics)
        } else {
            pane
        }
    }

    @ViewBuilder
    private var pane: some View {
        switch desk.pane {
        case .loupe:
            MonitorLoupe(desk: desk, metrics: metrics)
        case .grid:
            MonitorGrid(desk: desk, metrics: metrics, width: size.width)
        case .rankCompare:
            MonitorRankCompare(desk: desk, metrics: metrics)
        case .mediaPhoto:
            MonitorMediaPhoto(desk: desk, metrics: metrics)
        case .organise:
            HStack(spacing: 0) {
                if let photo = desk.library.organisePhoto {
                    desk.library.picture(photo, longEdge: metrics.photoEdge, fill: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(metrics.padding)
                }
                Rectangle().fill(palette.rule).frame(width: 1)
                MonitorList(desk: desk, title: "Organise", caption: desk.notice ?? desk.library.organiseProgress, palette: palette, metrics: metrics)
                    .frame(width: size.width * 0.32)
            }
        default:
            MonitorList(desk: desk, title: title, caption: caption, palette: palette, metrics: metrics)
        }
    }

    private var title: String {
        switch desk.pane {
        case .filters: return "Filters"
        case .rank: return "Rank"
        case .organiseHome: return "Organise"
        case .media(let project):
            guard let project else { return "All Media" }
            return desk.library.projects.first { $0.id == project }?.name ?? "Project"
        case .projects: return "Projects"
        case .settings: return "Settings"
        case .home: return "BestShot"
        default: return "Triage"
        }
    }

    private var caption: String {
        if let notice = desk.notice { return notice }
        if let warning = desk.marks.warning { return warning }
        switch desk.pane {
        case .media: return desk.mediaAll.isEmpty ? "Nothing here yet" : [desk.mediaQuery.isEmpty ? nil : "Finding “\(desk.mediaQuery)”", "\(desk.mediaItems.count) of \(desk.mediaAll.count) · \(desk.mediaSort.title)", "⌘K for tags, notes, sort and more"].compactMap { $0 }.joined(separator: " · ")
        default: return ""
        }
    }
}

// MARK: - Lists

/// Every list on the monitor. The lit row stays in view however it got there.
struct MonitorList: View {
    let desk: MonitorDesk
    let title: String
    let caption: String
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        let rows = desk.rows
        let lit = desk.litRowID
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.caption * 0.3) {
                Text(title)
                    .font(.heading(metrics.title * 1.5))
                    .foregroundStyle(palette.ink)
                if !caption.isEmpty {
                    Text(caption).font(.mono(metrics.caption)).foregroundStyle(palette.muted)
                }
            }
            .padding(.horizontal, metrics.padding)
            .padding(.top, metrics.padding)
            .padding(.bottom, metrics.caption)
            HairlineRule(palette: palette)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if let group = row.group, index == 0 || rows[index - 1].group != group {
                                Text(group)
                                    .font(.mono(metrics.caption, medium: true))
                                    .foregroundStyle(palette.dim)
                                    .padding(.horizontal, metrics.padding)
                                    .padding(.top, metrics.text)
                                    .padding(.bottom, metrics.caption * 0.4)
                            }
                            rowView(row, isLit: row.id == lit)
                                .id(row.id)
                        }
                    }
                    .padding(.bottom, metrics.padding)
                }
                .onChange(of: lit, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rowView(_ row: MonitorRow, isLit: Bool) -> some View {
        let height = metrics.text * 3
        return HStack(spacing: metrics.text * 0.7) {
            if let isOn = row.isOn {
                Text(isOn ? "●" : "○")
                    .font(.mono(metrics.text))
                    .foregroundStyle(isLit ? palette.accentInk : isOn ? palette.accent : palette.dim)
            }
            if let photo = row.photo {
                desk.library.picture(photo, longEdge: 300, fill: true)
                    .frame(width: height, height: height)
                    .clipped()
            }
            Text(row.title)
                .font(.mono(metrics.text, medium: isLit))
                .foregroundStyle(isLit ? palette.accentInk : palette.ink)
                .lineLimit(1)
            Spacer(minLength: metrics.text)
            if let detail = row.detail {
                Text(detail)
                    .font(.mono(metrics.caption))
                    .foregroundStyle(isLit ? palette.accentInk : palette.muted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, metrics.padding)
        .padding(.vertical, metrics.caption * 0.45)
        .frame(minHeight: row.photo == nil ? metrics.text * 2.2 : height + metrics.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isLit ? palette.accent : .clear)
    }
}

// MARK: - The photo

private struct MonitorLoupe: View {
    let desk: MonitorDesk
    let metrics: MonitorMetrics

    private var palette: Theme.Palette { Theme.viewfinder }

    var body: some View {
        VStack(spacing: 0) {
            if let current = desk.current {
                GeometryReader { geo in
                    HStack(spacing: metrics.caption) {
                        if let pinned = desk.pinned {
                            photo(pinned, in: CGSize(width: (geo.size.width - metrics.caption) / 2, height: geo.size.height))
                        }
                        photo(current, in: CGSize(width: desk.pinned == nil ? geo.size.width : (geo.size.width - metrics.caption) / 2,
                                                  height: geo.size.height))
                    }
                }
                HairlineRule(palette: palette)
                HStack(alignment: .top, spacing: metrics.padding) {
                    if let pinned = desk.pinned {
                        MonitorMarkStrip(desk: desk, id: pinned, metrics: metrics)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    MonitorMarkStrip(desk: desk, id: current, metrics: metrics)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let line = statusLine {
                        Text(line).font(.mono(metrics.caption)).foregroundStyle(palette.muted)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, metrics.padding)
                .padding(.vertical, metrics.caption * 0.8)
            } else {
                MonitorNotice(title: "Nothing here", line: "No photo matches the filters. f to change them.",
                              palette: palette, metrics: metrics)
            }
        }
    }

    private func photo(_ id: String, in size: CGSize) -> some View {
        let reach = CGSize(width: size.width * (desk.zoom - 1) / 2, height: size.height * (desk.zoom - 1) / 2)
        return desk.library.picture(id, longEdge: metrics.photoEdge * min(desk.zoom, 2), fill: false)
            .frame(width: size.width, height: size.height)
            .scaleEffect(desk.zoom)
            .offset(x: -desk.pan.x * reach.width, y: -desk.pan.y * reach.height)
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    private var statusLine: String? {
        guard let position = desk.position else { return nil }
        var parts = ["\(position.at) / \(position.of)"]
        let waiting = desk.library.triageWaiting
        if waiting > 0 { parts.append("\(waiting) to delete") }
        if desk.filter.isActive { parts.append("filtered") }
        if desk.zoom > 1 { parts.append("\(Int(desk.zoom))×") }
        if let notice = desk.notice { parts.append(notice) }
        if let warning = desk.marks.warning { parts.append(warning) }
        if desk.showInfo, let current = desk.current { parts += desk.library.details(current) }
        return parts.joined(separator: "  ·  ")
    }
}

/// A photo's stars, colour and tags.
struct MonitorMarkStrip: View {
    let desk: MonitorDesk
    let id: String
    let metrics: MonitorMetrics

    private var palette: Theme.Palette { Theme.viewfinder }

    var body: some View {
        let mark = desk.marks.mark(id)
        let colour = desk.colour(id)
        HStack(spacing: metrics.text) {
            HStack(spacing: metrics.caption * 0.5) {
                Rectangle()
                    .fill(colour.map(Theme.label) ?? .clear)
                    .overlay(Rectangle().stroke(palette.rule, lineWidth: 1))
                    .frame(width: metrics.text, height: metrics.text)
                Text(colour.map { desk.library.labelName($0) } ?? "No colour")
                    .foregroundStyle(colour == nil ? palette.dim : palette.ink)
            }
            Text(starText(mark.rating)).foregroundStyle(mark.rating > 0 ? palette.ink : palette.dim)
            if desk.library.isFavourite(id) { Text("♥").foregroundStyle(palette.accent) }
            if !mark.tags.isEmpty {
                Text(mark.tags.joined(separator: "  ")).foregroundStyle(palette.muted).lineLimit(1)
            }
        }
        .font(.mono(metrics.text))
    }
}

private struct MonitorMediaPhoto: View {
    let desk: MonitorDesk
    let metrics: MonitorMetrics

    var body: some View {
        if desk.mediaItems.indices.contains(desk.mediaIndex) {
            let item = desk.mediaItems[desk.mediaIndex]
            VStack(spacing: 0) {
                desk.library.picture(item.id, longEdge: metrics.photoEdge, fill: false)
                    .id(item.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HairlineRule(palette: Theme.viewfinder)
                HStack {
                    Text(item.title).foregroundStyle(Theme.viewfinder.ink)
                    Text(item.tags.joined(separator: "  ")).foregroundStyle(Theme.viewfinder.muted)
                    if !item.note.isEmpty { Text("“\(item.note)”").foregroundStyle(Theme.viewfinder.muted) }
                    Spacer()
                    if desk.slideshow { Text("Slideshow · p stops").foregroundStyle(Theme.viewfinder.muted) }
                    Text("\(desk.mediaIndex + 1) / \(desk.mediaItems.count)").foregroundStyle(Theme.viewfinder.muted)
                }
                .font(.mono(metrics.text))
                .lineLimit(1)
                .padding(.horizontal, metrics.padding)
                .padding(.vertical, metrics.caption * 0.8)
            }
        }
    }
}

private struct MonitorGrid: View {
    let desk: MonitorDesk
    let metrics: MonitorMetrics
    let width: CGFloat

    var body: some View {
        let columns = max(3, Int(width / (metrics.text * 11)))
        let ids = desk.library.triageIDs
        let shown = desk.visible
        let current = desk.current
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                    ForEach(shown, id: \.self) { index in
                        tile(ids[index], isLit: ids[index] == current)
                            .id(ids[index])
                    }
                }
                .padding(metrics.padding)
            }
            .onChange(of: current, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .onChange(of: columns, initial: true) { _, count in desk.gridColumns = count }
    }

    private func tile(_ id: String, isLit: Bool) -> some View {
        Theme.table.tile
            .aspectRatio(1, contentMode: .fit)
            .overlay { desk.library.picture(id, longEdge: 400, fill: true) }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if let colour = desk.colour(id) {
                    Rectangle().fill(Theme.label(colour))
                        .frame(width: metrics.text, height: metrics.text)
                }
            }
            .overlay(alignment: .bottomLeading) {
                let rating = desk.marks.mark(id).rating
                if rating > 0 {
                    Text(String(repeating: "★", count: rating))
                        .font(.mono(metrics.caption))
                        .foregroundStyle(Theme.viewfinder.ink)
                        .padding(.horizontal, 4)
                        .background(Color.black.opacity(0.6))
                }
            }
            .overlay { Rectangle().stroke(isLit ? Theme.table.accent : .clear, lineWidth: 4) }
    }
}

private struct MonitorRankCompare: View {
    let desk: MonitorDesk
    let metrics: MonitorMetrics

    var body: some View {
        if let board = desk.compareBoard, let run = board.compare {
            VStack(spacing: 0) {
                if let pair = run.pair {
                    HStack(spacing: metrics.caption) {
                        board.media.fullImage(pair.left).id(pair.left).frame(maxWidth: .infinity, maxHeight: .infinity)
                        board.media.fullImage(pair.right).id(pair.right).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    HairlineRule(palette: Theme.viewfinder)
                    Text("Which is better? \(run.progress.asked) asked")
                        .font(.mono(metrics.text))
                        .foregroundStyle(Theme.viewfinder.muted)
                        .padding(metrics.caption)
                } else {
                    MonitorNotice(title: "Done", line: "esc saves the order.", palette: Theme.viewfinder, metrics: metrics)
                }
            }
        }
    }
}

// MARK: - On top

private struct MonitorOverlayView: View {
    let desk: MonitorDesk
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        switch desk.overlay {
        case .entry(let entry): panel(entryView(entry))
        case .finish(let finish): panel(finishView(finish))
        case .help: panel(helpView)
        case nil: EmptyView()
        }
    }

    private var sheet: Theme.Palette { Theme.viewfinder }

    private func panel(_ content: some View) -> some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: metrics.text * 44, alignment: .leading)
                .background(sheet.paper)
                .overlay(Rectangle().stroke(sheet.rule, lineWidth: 1))
                .padding(.top, metrics.padding * 2)
                .padding(.horizontal, metrics.padding)
        }
        .environment(\.colorScheme, .dark)
    }

    private func line(_ text: String, detail: String? = nil, isLit: Bool) -> some View {
        HStack {
            Text(text).font(.mono(metrics.text, medium: isLit))
                .foregroundStyle(isLit ? sheet.accentInk : sheet.ink)
            Spacer(minLength: metrics.text)
            if let detail {
                Text(detail).font(.mono(metrics.caption)).foregroundStyle(isLit ? sheet.accentInk : sheet.muted)
            }
        }
        .padding(.horizontal, metrics.text)
        .padding(.vertical, metrics.caption * 0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isLit ? sheet.accent : .clear)
    }

    @ViewBuilder
    private func entryView(_ entry: MonitorEntry) -> some View {
        VStack(alignment: .leading, spacing: metrics.caption) {
            Text(entry.title).font(.mono(metrics.caption)).foregroundStyle(sheet.muted)
            HStack(spacing: 1) {
                Text(entry.text.isEmpty ? " " : entry.text)
                    .font(.mono(metrics.title))
                    .foregroundStyle(sheet.ink)
                if !entry.text.isEmpty { Caret(font: .mono(metrics.title), color: sheet.accent) }
            }
            if entry.kind == .album {
                if !entry.suggestions.isEmpty {
                    Text(entry.chosen == nil ? "Already there? ↓ to choose one, or ↵ uses \u{201C}\(entry.text.trimmingCharacters(in: .whitespaces))\u{201D} as typed"
                         : "↵ files it there")
                        .font(.mono(metrics.caption))
                        .foregroundStyle(sheet.muted)
                }
            } else if !entry.suggestions.isEmpty {
                Text(entry.suggestions.joined(separator: "   "))
                    .font(.mono(metrics.caption))
                    .foregroundStyle(sheet.muted)
                    .lineLimit(1)
            }
        }
        .padding(metrics.text)
        if entry.kind == .album, !entry.suggestions.isEmpty {
            HairlineRule(palette: sheet)
            ForEach(Array(entry.suggestions.enumerated()), id: \.offset) { i, title in
                line(title, isLit: i == entry.chosen)
            }
            Spacer().frame(height: metrics.caption * 0.5)
        }
    }

    private func finishView(_ finish: MonitorFinish) -> some View {
        let waiting = desk.library.triageWaiting
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.caption * 0.5) {
                Text("Finish Triage").font(.heading(metrics.title * 1.3)).foregroundStyle(sheet.ink)
                Text(summary(waiting, finish)).font(.mono(metrics.text)).foregroundStyle(sheet.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(metrics.text)
            HairlineRule(palette: sheet)
            ForEach(Array(finish.choices.enumerated()), id: \.offset) { _, choice in
                line(title(choice, waiting), isLit: choice == finish.chosen)
            }
            Spacer().frame(height: metrics.caption)
        }
    }

    private func summary(_ waiting: Int, _ finish: MonitorFinish) -> String {
        if finish.isDeleting { return "Confirm on your \(DeviceName.name). iOS asks there." }
        if let message = finish.message { return message }
        if waiting == 0 { return "Nothing marked to delete." }
        return "\(waiting == 1 ? "1 photo goes" : "\(waiting) photos go") to Recently Deleted, recoverable for 30 days. iOS asks on the \(DeviceName.name) first."
    }

    private func title(_ choice: MonitorFinish.Choice, _ waiting: Int) -> String {
        switch choice {
        case .delete: return "Delete \(waiting) photo\(waiting == 1 ? "" : "s")"
        case .finish: return "Finish"
        case .keepGoing: return "Keep triaging"
        }
    }

    private var helpView: some View {
        let keys = desk.pageKeys
        return VStack(alignment: .leading, spacing: 0) {
            Text("All keys").font(.heading(metrics.title * 1.3)).foregroundStyle(sheet.ink)
                .padding(metrics.text)
            HairlineRule(palette: sheet)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(keys.enumerated()), id: \.offset) { index, key in
                            line(key.keys, detail: key.label, isLit: index == desk.helpRow).id(index)
                        }
                    }
                }
                .frame(maxHeight: metrics.text * 30)
                .onChange(of: desk.helpRow) { _, row in proxy.scrollTo(row, anchor: .center) }
            }
        }
    }
}

/// Glue or Multi Crop, open on the phone, drawn big on the monitor: the same
/// picture the editor draws, fitted to the screen, with no gestures. The keys
/// reach the editor through the desk (`ToolHolder`).
private struct MonitorToolScreen: View {
    let tool: ToolHolder.Open
    let palette: Theme.Palette
    let metrics: MonitorMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.padding * 0.4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: metrics.title, weight: .semibold)).foregroundStyle(palette.ink)
                Spacer()
                Text(detail).font(.system(size: metrics.caption)).foregroundStyle(palette.muted).monospacedDigit()
            }
            GeometryReader { (geo: GeometryProxy) in
                picture(in: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
            if case .multiCrop(let s) = tool, s.showStrip, !s.edit.boxes.isEmpty {
                MultiCropStrip(session: s, height: metrics.text * 4, interactive: false)
            }
            if let line {
                Text(line).font(.system(size: metrics.caption)).foregroundStyle(palette.muted).lineLimit(2)
            }
        }
        .padding(metrics.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func picture(in area: CGSize) -> some View {
        switch tool {
        case .glue(let s):
            if let plan = s.shownPlan {
                let scale = fit(CGSize(width: plan.width, height: plan.height), in: area) * s.zoom
                GlueCanvasPicture(session: s, plan: plan, scale: scale)
            } else {
                Text("Add at least two photos on the \(DeviceName.name).").font(.system(size: metrics.text)).foregroundStyle(palette.muted)
            }
        case .multiCrop(let s):
            if let source = s.source {
                let scale = fit(CGSize(width: source.width, height: source.height), in: area) * s.zoom
                ZStack(alignment: .topLeading) {
                    Image(decorative: source.preview, scale: 1).resizable().interpolation(.high)
                    MultiCropBoxesLayer(session: s, scale: scale, chip: max(24, metrics.text * 1.4))
                }
                .frame(width: CGFloat(source.width) * scale, height: CGFloat(source.height) * scale)
            } else {
                Text("Choose an image on the \(DeviceName.name).").font(.system(size: metrics.text)).foregroundStyle(palette.muted)
            }
        case .looks(let s):
            if let image = s.shown {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium).scaledToFit()
            } else {
                Text("Choose a photo on the \(DeviceName.name).").font(.system(size: metrics.text)).foregroundStyle(palette.muted)
            }
        }
    }

    private func fit(_ size: CGSize, in area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(area.width / size.width, area.height / size.height)
    }

    private var title: String {
        switch tool {
        case .glue(let s): return s.before ? "Glue · before" : "Glue"
        case .multiCrop(let s): return s.renumbering != nil ? "Multi Crop · renumbering" : "Multi Crop"
        case .looks(let s): return s.before ? "Looks · before" : "Looks"
        }
    }

    private var detail: String {
        switch tool {
        case .glue(let s):
            guard let plan = s.plan else { return "\(s.images.count) photos" }
            return "\(s.images.count) photos · \(plan.width.formatted()) × \(plan.height.formatted()) · \(s.format.title)"
        case .multiCrop(let s):
            guard let source = s.source else { return "" }
            let n = s.included.count
            return "\(source.name) · \(n) photo\(n == 1 ? "" : "s") · \(s.format.title)"
        case .looks(let s):
            return MonitorToolScreen.looksDetail(s)
        }
    }

    private var line: String? {
        switch tool {
        case .glue(let s):
            if s.busy { return s.phase }
            return s.error ?? s.validation ?? s.notice
        case .multiCrop(let s):
            if s.busy { return s.phase }
            if s.renumbering != nil { return "Press 1–9 for the boxes in their new order. Esc ends." }
            return s.error ?? s.validation ?? s.notice
        case .looks(let s):
            if s.busy { return s.phase }
            return s.error ?? s.notice
        }
    }
}

extension MonitorToolScreen {
    /// The layers, the lit one marked, and the setting the arrows change.
    @MainActor
    static func looksDetail(_ s: LooksSession) -> String {
        let names = s.layers.enumerated().map { i, l in
            let title = s.effect(of: l)?.title ?? l.effect
            return (i == s.selected ? "› " : "") + (l.enabled ? title : "(\(title))")
        }
        var detail = names.isEmpty ? "No layers" : names.joined(separator: "  ")
        if let i = s.selected, s.layers.indices.contains(i) {
            let params = s.keyParams
            if s.focusedParam < params.count {
                let p = params[s.focusedParam]
                detail += " · \(p.title) \(p.describe(s.layers[i].params[p.id] ?? p.defaultValue))"
            } else {
                detail += " · Opacity \(Int((s.layers[i].opacity * 100).rounded()))%"
            }
        }
        if s.exportsInk { detail += " · ink only" }
        return detail
    }
}
