import SwiftUI

/// Two Ink: painting the red (spot) areas over the look's preview (Dan, 6 Dec
/// 2026), with a finger, the Pencil or the mouse. Add grows the spot area,
/// Remove shrinks it even where Tone or Colour chose it, Erase goes back to
/// those; a soft round brush, or a Rectangle or Lasso with a feather; Undo and
/// Clear. Each finished stroke is saved (LookMaskStore) and the look redraws.
struct LooksPaintView: View {
    @Bindable var session: LooksSession
    /// The layer being painted.
    var index: Int
    @Environment(\.dismiss) private var dismiss

    @State private var mask: LooksMask?
    @State private var tool: PaintTool = .add
    @State private var shape: PaintShape = .brush
    @State private var size: Double = 28
    @State private var soft: Double = 0.5
    @State private var feather: Double = 6
    @State private var stroke: [CGPoint] = []
    @State private var overlay: CGImage?
    @State private var pointScale = 1.0
    @State private var opened = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                Rectangle().fill(Theme.table.rule).frame(height: 1)
                tools
            }
            .background(Theme.table.paper)
            .navigationTitle("Paint the red")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { if mask?.undo() == true { changed() } } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!(mask?.canUndo ?? false))
                        .keyboardShortcut("z", modifiers: .command)
                        .help("Undo the last stroke (⌘Z)")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .onAppear(perform: open)
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 620)
        #endif
    }

    private var picture: CGImage? { session.rendered ?? session.base }

    private var canvas: some View {
        GeometryReader { geo in
            let iw = CGFloat(mask?.width ?? picture?.width ?? 1), ih = CGFloat(mask?.height ?? picture?.height ?? 1)
            let s = min(geo.size.width / iw, geo.size.height / ih)
            let rect = CGRect(x: (geo.size.width - iw * s) / 2, y: (geo.size.height - ih * s) / 2, width: iw * s, height: ih * s)
            ZStack(alignment: .topLeading) {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().interpolation(.medium)
                        .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                }
                if let overlay {
                    Image(decorative: overlay, scale: 1).resizable().interpolation(.none)
                        .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                }
                if shape != .brush, stroke.count > 1 {
                    Path { p in
                        let pts = (shape == .rect ? Self.corners(stroke.first!, stroke.last!) : stroke)
                            .map { CGPoint(x: rect.minX + $0.x * s, y: rect.minY + $0.y * s) }
                        p.addLines(pts); p.closeSubpath()
                    }
                    .stroke(Theme.table.ink, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in draw(CGPoint(x: (g.location.x - rect.minX) / s, y: (g.location.y - rect.minY) / s), scale: s) }
                .onEnded { _ in finish() })
            .accessibilityElement()
            .accessibilityLabel("The picture: drag to paint")
            .accessibilityIdentifier("looks.paint.canvas")
        }
        .padding(8)
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Tool", selection: $tool) {
                Text("Add").tag(PaintTool.add); Text("Remove").tag(PaintTool.remove); Text("Erase").tag(PaintTool.erase)
            }
            .pickerStyle(.segmented)
            Picker("Shape", selection: $shape) {
                Text("Brush").tag(PaintShape.brush); Text("Rectangle").tag(PaintShape.rect); Text("Lasso").tag(PaintShape.lasso)
            }
            .pickerStyle(.segmented)
            if shape == .brush {
                slider("Size", "\(Int(size)) pt", $size, 4...120, 1)
                slider("Soft edge", "\(Int((soft * 100).rounded()))%", $soft, 0...1, 0.05)
            } else {
                slider("Feather", "\(Int(feather)) pt", $feather, 0...40, 1)
            }
            HStack(alignment: .top) {
                FormNote("Red adds to the spot area, blue takes away from it. Erase goes back to Tone and Colour.")
                Spacer()
                Button("Clear") { mask?.clear(); changed() }.buttonStyle(.text).disabled(mask?.isEmpty ?? true)
            }
        }
        .labelsHidden()
        .padding(16)
    }

    private func slider(_ title: String, _ value: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title).font(.row); Spacer(); Text(value).font(.small).monospacedDigit().foregroundStyle(Theme.table.muted) }
            Slider(value: v, in: range, step: step).accessibilityLabel(title)
        }
    }

    static func corners(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] { [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y)] }

    // MARK: Painting

    private func open() {
        guard !opened else { return }
        opened = true
        let w = picture?.width ?? 640, h = picture?.height ?? 480
        let id = session.layers.indices.contains(index) ? session.layers[index].text("mask") : ""
        mask = LookMaskStore.load(id, width: w, height: h) ?? LooksMask(width: w, height: h)
        overlay = mask?.overlay()
    }

    private func draw(_ p: CGPoint, scale s: CGFloat) {
        guard mask != nil else { return }
        if stroke.isEmpty { mask?.checkpoint() }
        pointScale = Double(max(s, 0.01))
        if shape == .brush {
            let r = size / 2 / pointScale
            if let last = stroke.last { mask?.line(from: last, to: p, radius: r, soft: soft, tool: tool) }
            else { mask?.dab(x: Double(p.x), y: Double(p.y), radius: r, soft: soft, tool: tool) }
            overlay = mask?.overlay()
        }
        stroke.append(p)
    }

    private func finish() {
        defer { stroke = [] }
        if shape != .brush, stroke.count > 1 {
            mask?.fill(shape == .rect ? Self.corners(stroke.first!, stroke.last!) : stroke, feather: feather / pointScale, tool: tool)
        }
        changed()
    }

    /// Saves the mask under a new id and sets it on the layer: one step of Undo in Looks, and a redraw.
    private func changed() {
        overlay = mask?.overlay()
        guard let mask, session.layers.indices.contains(index) else { return }
        do {
            let id = try LookMaskStore.save(mask)
            session.set("mask", .text(id), at: index)
        } catch {
            session.error = error.localizedDescription
        }
    }
}
