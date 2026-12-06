//
//  Two Ink's painted mask (Dan, 6 Dec 2026): two layers the size of the preview, "add" (the spot area grows) and
//  "remove" (it shrinks, even where Tone or Colour chose it), painted with a soft round brush or filled as a
//  rectangle or lasso with a feather. Saved for the server as one PNG, red = add, green = remove (the spec's "mask"),
//  so a look can be painted again later. Plain Foundation, CoreGraphics and ImageIO: tested in BestShotTests/LooksTests.
//

import CoreGraphics
import Foundation
import ImageIO

enum PaintTool: String, CaseIterable { case add, remove, erase }
enum PaintShape: String, CaseIterable { case brush, rect, lasso }

struct LooksMask: Equatable {
    private(set) var width: Int
    private(set) var height: Int
    private(set) var add: [UInt8]
    private(set) var remove: [UInt8]
    private var undoStack: [([UInt8], [UInt8])] = []

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        add = [UInt8](repeating: 0, count: self.width * self.height)
        remove = add
    }

    static func == (a: LooksMask, b: LooksMask) -> Bool { a.width == b.width && a.height == b.height && a.add == b.add && a.remove == b.remove }

    var isEmpty: Bool { !add.contains { $0 != 0 } && !remove.contains { $0 != 0 } }
    var canUndo: Bool { !undoStack.isEmpty }

    /// Before a stroke or a fill: one step of Undo.
    mutating func checkpoint() {
        undoStack.append((add, remove))
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let last = undoStack.popLast() else { return false }
        add = last.0; remove = last.1
        return true
    }

    mutating func clear() {
        checkpoint()
        add = [UInt8](repeating: 0, count: width * height)
        remove = add
    }

    /// How much one pixel takes of the tool, 0...1, applied the same way by the brush and the fills.
    private mutating func apply(_ i: Int, _ v: Double, _ tool: PaintTool) {
        guard v > 0 else { return }
        let keep = 1 - min(v, 1)
        switch tool {
        case .add:
            add[i] = max(add[i], UInt8((min(v, 1) * 255).rounded()))
            remove[i] = UInt8((Double(remove[i]) * keep).rounded())
        case .remove:
            remove[i] = max(remove[i], UInt8((min(v, 1) * 255).rounded()))
            add[i] = UInt8((Double(add[i]) * keep).rounded())
        case .erase:
            add[i] = UInt8((Double(add[i]) * keep).rounded())
            remove[i] = UInt8((Double(remove[i]) * keep).rounded())
        }
    }

    /// The brush's strength at distance d from its centre: full inside, fading over the soft edge.
    static func brush(_ d: Double, radius r: Double, soft: Double) -> Double {
        let inner = r * (1 - min(max(soft, 0), 1))
        if d <= inner { return 1 }
        if d >= r { return 0 }
        return 1 - (d - inner) / max(r - inner, 1e-6)
    }

    /// One dab of the round brush (centre and radius in mask pixels).
    mutating func dab(x: Double, y: Double, radius: Double, soft: Double, tool: PaintTool) {
        let r = max(0.5, radius)
        let x0 = max(0, Int(floor(x - r))), x1 = min(width - 1, Int(ceil(x + r)))
        let y0 = max(0, Int(floor(y - r))), y1 = min(height - 1, Int(ceil(y + r)))
        guard x0 <= x1, y0 <= y1 else { return }
        for py in y0...y1 {
            for px in x0...x1 {
                let d = hypot(Double(px) + 0.5 - x, Double(py) + 0.5 - y)
                apply(py * width + px, Self.brush(d, radius: r, soft: soft), tool)
            }
        }
    }

    /// A stroke from one point to the next: dabs a sixth of the size apart.
    mutating func line(from a: CGPoint, to b: CGPoint, radius: Double, soft: Double, tool: PaintTool) {
        let d = hypot(Double(b.x - a.x), Double(b.y - a.y))
        let step = max(1, radius / 3)
        var t = step
        while t <= d {
            dab(x: Double(a.x) + Double(b.x - a.x) * t / d, y: Double(a.y) + Double(b.y - a.y) * t / d, radius: radius, soft: soft, tool: tool)
            t += step
        }
        dab(x: Double(b.x), y: Double(b.y), radius: radius, soft: soft, tool: tool)
    }

    /// A closed area (a rectangle's corners or a lasso's points, in mask pixels) with a feather in pixels.
    mutating func fill(_ points: [CGPoint], feather: Double, tool: PaintTool) {
        guard points.count >= 3 else { return }
        var cover = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = cover.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // CGContext's origin is the bottom left; the mask's rows run top down.
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addLines(between: points)
            ctx.closePath()
            ctx.fillPath()
            return true
        }
        guard drawn else { return }
        var v = cover.map { Double($0) / 255 }
        if feather >= 0.5 { v = Self.blur(v, width, height, radius: feather) }
        for i in 0..<v.count { apply(i, v[i], tool) }
    }

    /// Three box blurs (about a Gaussian of the radius), for the feather.
    static func blur(_ a: [Double], _ w: Int, _ h: Int, radius: Double) -> [Double] {
        let r = max(1, Int((radius / 1.7).rounded()))
        var cur = a, tmp = a
        for _ in 0..<3 {
            for y in 0..<h {                        // across
                var sum = 0.0
                for x in -r...r { sum += cur[y * w + min(max(x, 0), w - 1)] }
                for x in 0..<w {
                    tmp[y * w + x] = sum / Double(2 * r + 1)
                    sum += cur[y * w + min(x + r + 1, w - 1)] - cur[y * w + max(x - r, 0)]
                }
            }
            for x in 0..<w {                        // down
                var sum = 0.0
                for y in -r...r { sum += tmp[min(max(y, 0), h - 1) * w + x] }
                for y in 0..<h {
                    cur[y * w + x] = sum / Double(2 * r + 1)
                    sum += tmp[min(y + r + 1, h - 1) * w + x] - tmp[max(y - r, 0) * w + x]
                }
            }
        }
        return cur
    }

    // MARK: files

    /// The PNG the server keeps: red = add, green = remove, blue 0, opaque.
    func png() -> Data? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            px[i * 4] = add[i]; px[i * 4 + 1] = remove[i]; px[i * 4 + 3] = 255
        }
        guard let image = Self.image(px, width, height, alpha: .noneSkipLast) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A saved mask, stretched to this size.
    static func from(png data: Data, width: Int, height: Int) -> LooksMask? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var m = LooksMask(width: width, height: height)
        var px = [UInt8](repeating: 0, count: m.width * m.height * 4)
        let ok: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: m.width, height: m.height, bitsPerComponent: 8, bytesPerRow: m.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: m.width, height: m.height))
            return true
        }
        guard ok else { return nil }
        for i in 0..<(m.width * m.height) { m.add[i] = px[i * 4]; m.remove[i] = px[i * 4 + 1] }
        return m
    }

    /// What's painted, to lay over the picture: red where it adds, blue where it removes, half see-through.
    func overlay() -> CGImage? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let a = Double(add[i]) / 255 * 0.5, r = Double(remove[i]) / 255 * 0.5
            let alpha = min(1, a + r)
            guard alpha > 0 else { continue }
            // premultiplied: red for add, a cool blue for remove
            px[i * 4] = UInt8((255 * a).rounded())
            px[i * 4 + 1] = UInt8((0x6B * r).rounded())
            px[i * 4 + 2] = UInt8((255 * r).rounded())
            px[i * 4 + 3] = UInt8((alpha * 255).rounded())
        }
        return Self.image(px, width, height, alpha: .premultipliedLast)
    }

    private static func image(_ px: [UInt8], _ w: Int, _ h: Int, alpha: CGImageAlphaInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Two Ink's painted masks, kept by id in Application Support/Looks Masks/<id>.png (the spec's mask reference, so a
/// saved look can be painted again). A mask never changes once saved: painting more saves a new one.
enum LookMaskStore {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("Looks Masks", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func validID(_ s: String) -> Bool {
        s.count <= 64 && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }

    private static var cache: [String: Data] = [:]
    private static let lock = NSLock()

    /// Saves the mask's PNG under a new id; "" for an empty mask (no paint).
    static func save(_ mask: LooksMask) throws -> String {
        if mask.isEmpty { return "" }
        guard let png = mask.png() else { throw LookRenderError.unreadable }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16)
        try png.write(to: folder.appendingPathComponent("\(id).png"), options: .atomic)
        lock.lock(); cache[String(id)] = png; lock.unlock()
        return String(id)
    }

    static func png(_ id: String) -> Data? {
        guard !id.isEmpty, validID(id) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let d = cache[id] { return d }
        let d = try? Data(contentsOf: folder.appendingPathComponent("\(id).png"))
        if let d { cache[id] = d }
        return d
    }

    /// The mask stretched to a size (the renderer's cells, or the painter's canvas); nil when it isn't here.
    static func load(_ id: String, width: Int, height: Int) -> LooksMask? {
        png(id).flatMap { LooksMask.from(png: $0, width: width, height: height) }
    }
}
