import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO

// Draws a stack of Looks over a photo with Core Image: most effects are Metal
// kernels (LookKernels.metal); Dither and Pixel Sort run on the CPU between
// them (LookCPU.swift). The working space is sRGB, so kernels see the values
// the spec talks about. The same code draws the live preview (a smaller copy)
// and the export (full size): sizes are in the spec's refpx, scaled to each.

enum LookRenderError: LocalizedError {
    case kernels
    case unreadable
    var errorDescription: String? {
        switch self {
        case .kernels: return "Looks couldn't load its effects."
        case .unreadable: return "This image couldn't be read."
        }
    }
}

/// The compiled kernels, loaded once.
enum LookKernels {
    static let library: Data? = {
        for bundle in [Bundle.main] + Bundle.allBundles + Bundle.allFrameworks {
            if let url = bundle.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) {
                if (try? CIKernel(functionName: "looksHalftone", fromMetalLibraryData: data)) != nil { return data }
            }
        }
        return nil
    }()

    private static func general(_ name: String) -> CIKernel? {
        guard let library else { return nil }
        return try? CIKernel(functionName: name, fromMetalLibraryData: library)
    }

    private static func colour(_ name: String) -> CIColorKernel? {
        guard let library else { return nil }
        return try? CIColorKernel(functionName: name, fromMetalLibraryData: library)
    }

    static let halftone = general("looksHalftone")
    static let riso = general("looksRiso")
    static let photocopy = general("looksPhotocopy")
    static let etching = general("looksEtching")
    static let dotMatrix = general("looksDotMatrix")
    static let ascii = general("looksAscii")
    static let crt = general("looksCRT")
    static let glitch = general("looksGlitch")
    static let mix = colour("looksMix")
    static let inkMask = colour("looksInkMask")
    static let levels = colour("looksLevels")

    static var available: Bool { library != nil }
}

/// The ASCII effect's glyphs, drawn once per character set into one strip.
enum LookGlyphs {
    static let charsets: [String: String] = [
        "standard": " .:-=+*#%@",
        "blocks": " ░▒▓█",
        "binary": " 01",
        "detailed": " .'`^\",:;Il!i><~+_-?][}{1)(|/tfjrxnuvczXYUJCLQ0OZmwqpdbkhao*#MW&8%B@$",
    ]
    static let tile = CGSize(width: 36, height: 60)

    private static var cache: [String: CIImage] = [:]
    private static let lock = NSLock()

    static func characters(_ charset: String) -> [Character] { Array(charsets[charset] ?? charsets["standard"]!) }

    /// White glyphs on clear, lightest first, `tile` apart.
    static func atlas(_ charset: String) -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        if let made = cache[charset] { return made }
        let chars = characters(charset)
        let w = Int(tile.width) * chars.count, h = Int(tile.height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        var font = CTFontCreateWithName("IBMPlexMono-Regular" as CFString, tile.height * 0.82, nil)
        if (CTFontCopyFamilyName(font) as String) != "IBM Plex Mono" {
            font = CTFontCreateWithName("Menlo-Regular" as CFString, tile.height * 0.82, nil)
        }
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        for (i, c) in chars.enumerated() where c != " " {
            let text = NSAttributedString(string: String(c), attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
            ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, [])
            let isBlock = ("░▒▓█" as String).contains(c)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: CGFloat(i) * tile.width, y: 0, width: tile.width, height: tile.height))
            if isBlock {
                // Shade blocks fill the cell edge to edge, as on a terminal.
                ctx.translateBy(x: CGFloat(i) * tile.width, y: 0)
                ctx.scaleBy(x: tile.width / max(bounds.width, 1), y: tile.height / max(bounds.height, 1))
                ctx.textPosition = CGPoint(x: -bounds.minX, y: -bounds.minY)
            } else {
                let descent = CTFontGetDescent(font)
                ctx.textPosition = CGPoint(x: CGFloat(i) * tile.width + (tile.width - bounds.width) / 2 - bounds.minX,
                                           y: descent + (tile.height - CTFontGetAscent(font) - descent) / 2)
            }
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        let image = ctx.makeImage().map { CIImage(cgImage: $0) } ?? CIImage.empty()
        cache[charset] = image
        return image
    }
}

final class LookRenderer: @unchecked Sendable {
    static let shared = LookRenderer()

    let context: CIContext
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init() {
        context = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ])
    }

    // MARK: Loading

    /// The photo, upright, its long side at most `maxSide` (the preview), or
    /// full size up to 8192 px.
    func load(_ url: URL, maxSide: Int? = nil) throws -> CGImage {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw LookRenderError.unreadable }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let limit = min(maxSide ?? 8192, 8192)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(limit, max(w, h) > 0 ? max(w, h) : limit)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw LookRenderError.unreadable }
        return image
    }

    // MARK: Drawing

    /// The stack over `image`. `time` (0..<1) moves animated effects when `animate`.
    func render(_ image: CGImage, layers: [LookLayer], time: Double = 0, animate: Bool = false, inkOnly: Bool = false) throws -> CGImage {
        guard LookKernels.available else { throw LookRenderError.kernels }
        let ci = try renderCI(CIImage(cgImage: image), layers: layers, time: time, animate: animate, inkOnly: inkOnly)
        let format: CIFormat = inkOnly ? .RGBA8 : .RGBA8
        guard let out = context.createCGImage(ci, from: ci.extent, format: format, colorSpace: space) else { throw LookRenderError.unreadable }
        return out
    }

    func renderCI(_ input: CIImage, layers: [LookLayer], time: Double, animate: Bool, inkOnly: Bool) throws -> CIImage {
        var image = input.transformed(by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
        let extent = image.extent.integral
        image = image.cropped(to: extent)
        let unit = max(min(extent.width, extent.height) / 1000, 0.05)
        let spec = LookSpec.shared
        for layer in layers where layer.enabled {
            let l = layer.fitted(spec)
            guard let made = try apply(l, to: image, extent: extent, unit: unit, time: time, animate: animate) else { continue }
            if l.opacity >= 0.999 {
                image = made.cropped(to: extent)
            } else if let mix = LookKernels.mix {
                image = mix.apply(extent: extent, arguments: [image, made, Float(l.opacity)]) ?? made
            }
        }
        if inkOnly, let last = layers.last(where: { $0.enabled }), let mask = LookKernels.inkMask {
            let l = last.fitted(spec)
            let lumaOnly = l.effect == "dither" && !["ink-paper", "ink-paper-4"].contains(l.text("palette"))
            image = mask.apply(extent: extent, arguments: [image, vector(l.text("ink")), vector(l.text("paper")), lumaOnly ? Float(1) : Float(0)]) ?? image
        }
        return image.cropped(to: extent)
    }

    private func vector(_ hex: String) -> CIVector {
        let (r, g, b) = LookHex.rgb(hex)
        return CIVector(x: r, y: g, z: b, w: 1)
    }

    private func blurred(_ image: CIImage, _ sigma: CGFloat, _ extent: CGRect) -> CIImage {
        guard sigma > 0.3 else { return image.clampedToExtent() }
        return image.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: extent).clampedToExtent()
    }

    private func run(_ kernel: CIKernel?, _ extent: CGRect, _ args: [Any]) -> CIImage? {
        kernel?.apply(extent: extent, roiCallback: { _, _ in extent }, arguments: args)
    }

    /// The layer's input through its levels, when they're not the defaults.
    func levelled(_ l: LookLayer, _ image: CIImage, extent: CGRect) -> CIImage {
        guard let v = LookLevels.of(l), let kernel = LookKernels.levels else { return image }
        return kernel.apply(extent: extent, arguments: [image, Float(v.black), Float(v.white), Float(v.midtones)])?.cropped(to: extent) ?? image
    }

    private func apply(_ l: LookLayer, to input: CIImage, extent: CGRect, unit: CGFloat, time: Double, animate: Bool) throws -> CIImage? {
        let image = levelled(l, input, extent: extent)
        let ink = vector(l.text("ink")), paper = vector(l.text("paper"))
        func n(_ key: String) -> CGFloat { CGFloat(l.number(key)) }
        switch l.effect {
        case "dither":
            return try dither(l, image, extent: extent, unit: unit)
        case "pixel-sort":
            return try pixelSort(l, image, extent: extent)
        case "two-ink":
            return twoInk(l, image, extent: extent, unit: unit, time: time, animate: animate)
        case "halftone":
            let cell = max(2, n("cell") * unit)
            let shape: Float = ["dot": 0, "line": 1, "square": 2][l.text("shape")] ?? 0
            return run(LookKernels.halftone, extent, [blurred(image, cell * 0.3, extent), Float(cell), Float(n("angle") * .pi / 180),
                                                      shape, l.text("mode") == "cmyk" ? Float(1) : Float(0), ink, paper])
        case "risograph":
            let count = Int(n("inks"))
            let inks = (1...3).map { l.text("ink\($0)") }
            let p = Self.risoProjections(inks: Array(inks.prefix(count)), density: Double(n("density")))
            let pv = (0..<3).map { $0 < p.count ? CIVector(x: p[$0].0, y: p[$0].1, z: p[$0].2, w: 0) : CIVector(x: 0, y: 0, z: 0, w: 0) }
            return run(LookKernels.riso, extent, [blurred(image, 0.6 * unit, extent), vector(inks[0]), vector(inks[1]), vector(inks[2]), paper,
                                                  pv[0], pv[1], pv[2], Float(count), Float(n("misregistration") * unit), Float(n("grain")), Float(unit)])
        case "photocopy":
            return run(LookKernels.photocopy, extent, [blurred(image, 0.8 * unit, extent), Float(n("threshold")), Float(n("contrast")),
                                                       Float(n("noise")), Float(n("streaks")), ink, paper,
                                                       CIVector(x: extent.width, y: extent.height), Float(unit)])
        case "etching":
            let spacing = max(2, n("spacing") * unit)
            let toned = image.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.15])
            return run(LookKernels.etching, extent, [blurred(toned, spacing * 0.45, extent), Float(spacing), Float(n("angle") * .pi / 180),
                                                     Float(n("layers")), Float(n("weight")), ink, paper])
        case "dot-matrix":
            let dot = max(2, n("dot") * unit)
            return run(LookKernels.dotMatrix, extent, [blurred(image, dot * 0.35, extent), Float(dot), Float(n("gap")), Float(n("levels")),
                                                       l.text("mode") == "source" ? Float(1) : Float(0), ink, paper])
        case "ascii":
            let cell = max(4, n("cell") * unit)
            let charset = l.text("charset")
            let atlas = LookGlyphs.atlas(charset)
            let count = LookGlyphs.characters(charset).count
            guard let kernel = LookKernels.ascii else { return nil }
            let atlasExtent = atlas.extent
            return kernel.apply(extent: extent, roiCallback: { index, _ in index == 0 ? extent : atlasExtent },
                                arguments: [blurred(image, cell * 0.3, extent), atlas, Float(cell), Float(count),
                                            CIVector(x: LookGlyphs.tile.width, y: LookGlyphs.tile.height),
                                            l.text("mode") == "source" ? Float(1) : Float(0), l.flag("invert") ? Float(1) : Float(0), ink, paper])
        case "crt":
            let glow = image.clampedToExtent().applyingGaussianBlur(sigma: Double(6 * unit)).cropped(to: extent).clampedToExtent()
            return run(LookKernels.crt, extent, [image.clampedToExtent(), glow, CIVector(x: extent.width, y: extent.height),
                                                 Float(n("scanlines")), Float(n("curvature")), Float(n("aberration") * unit), Float(n("glow")),
                                                 Float(n("flicker")), Float(time), animate ? Float(1) : Float(0), paper, Float(unit)])
        case "glitch":
            let frame = animate ? Double(Int(time * Double(LookAnimation.frames))) : 0
            return run(LookKernels.glitch, extent, [image.clampedToExtent(), CIVector(x: extent.width, y: extent.height), Float(n("amount")),
                                                    Float(max(2, n("block") * unit)), Float(n("split") * unit), Float(n("seed") + frame * 31)])
        default:
            return nil
        }
    }

    /// Least-squares projections for the riso inks: density_i = p_i · (1 - rgb),
    /// so a mix of inks rebuilds the photo's darkness as closely as they can.
    static func risoProjections(inks: [String], density: Double) -> [(Double, Double, Double)] {
        let k: [[Double]] = inks.map { hex in
            let (r, g, b) = LookHex.rgb(hex)
            return [1 - r, 1 - g, 1 - b]
        }
        let n = k.count
        guard n > 0 else { return [] }
        var gram = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n { for j in 0..<n { gram[i][j] = zip(k[i], k[j]).map(*).reduce(0, +) + (i == j ? 0.04 : 0) } }
        guard let inverse = invert(gram) else { return [] }
        return (0..<n).map { i in
            var p = [0.0, 0.0, 0.0]
            for j in 0..<n { for c in 0..<3 { p[c] += inverse[i][j] * k[j][c] } }
            return (p[0] * density, p[1] * density, p[2] * density)
        }
    }

    private static func invert(_ m: [[Double]]) -> [[Double]]? {
        let n = m.count
        var a = m
        var inv = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for col in 0..<n {
            guard let pivot = (col..<n).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }), abs(a[pivot][col]) > 1e-9 else { return nil }
            a.swapAt(col, pivot)
            inv.swapAt(col, pivot)
            let d = a[col][col]
            for j in 0..<n { a[col][j] /= d; inv[col][j] /= d }
            for r in 0..<n where r != col {
                let f = a[r][col]
                for j in 0..<n { a[r][j] -= f * a[col][j]; inv[r][j] -= f * inv[col][j] }
            }
        }
        return inv
    }

    // MARK: CPU stages

    private func bitmap(_ image: CIImage, width: Int, height: Int) -> LookBitmap {
        var b = LookBitmap(width: width, height: height)
        b.pixels.withUnsafeMutableBytes { raw in
            context.render(image, toBitmap: raw.baseAddress!, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: space)
        }
        return b
    }

    private func image(_ b: LookBitmap) -> CIImage {
        let data = Data(b.pixels)
        return CIImage(bitmapData: data, bytesPerRow: b.width * 4, size: CGSize(width: b.width, height: b.height),
                       format: .RGBA8, colorSpace: space)
    }

    private func dither(_ l: LookLayer, _ input: CIImage, extent: CGRect, unit: CGFloat) throws -> CIImage {
        let cell = max(1, CGFloat(l.number("pixel")) * unit)
        let w = max(1, Int((extent.width / cell).rounded())), h = max(1, Int((extent.height / cell).rounded()))
        let sx = CGFloat(w) / extent.width, sy = CGFloat(h) / extent.height
        let small = input.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        var b = bitmap(small, width: w, height: h)
        let palette = LookDither.palette(l.text("palette"), ink: l.text("ink"), paper: l.text("paper"))
        LookDither.apply(&b, algorithm: l.text("algorithm"), palette: palette, contrast: l.number("contrast"))
        return image(b).samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(w), y: extent.height / CGFloat(h)))
            .cropped(to: extent)
    }

    private func twoInk(_ l: LookLayer, _ input: CIImage, extent: CGRect, unit: CGFloat, time: Double, animate: Bool) -> CIImage {
        let cell = max(1, (CGFloat(l.number("pixel")) * unit).rounded())
        let w = max(1, Int(extent.width / cell)), h = max(1, Int(extent.height / cell))
        let sx = CGFloat(w) / extent.width, sy = CGFloat(h) / extent.height
        let small = input.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let b = bitmap(small, width: w, height: h)
        let mask = LookMaskStore.load(l.text("mask"), width: w, height: h)
        let frames = LookAnimation.timing([l]).frames
        let frame = animate ? Int((time * Double(frames)).rounded(.down)) % max(frames, 1) : 0
        let (ink, spot) = LookTwoInk.cells(b, layer: l, mask: mask, t: time, animate: animate, frame: frame)
        let out = LookTwoInk.compose(ink: ink, spot: spot, cellsW: w, cellsH: h, width: Int(extent.width), height: Int(extent.height),
                                     misregistration: l.number("misregistration") * Double(unit))
        return image(out)
    }

    private func pixelSort(_ l: LookLayer, _ input: CIImage, extent: CGRect) throws -> CIImage {
        var b = bitmap(input, width: Int(extent.width), height: Int(extent.height))
        LookPixelSort.apply(&b, lower: l.number("lower"), upper: l.number("upper"),
                            vertical: l.text("direction") == "vertical", by: l.text("key"))
        // The bitmap's rows run top to bottom, as Core Image renders them, so it goes straight back.
        return image(b)
    }
}

enum LookAnimation {
    static let frames = 12
    static let fps = 12

    /// The loop of a stack: a moving layer with its own fps and seconds (Two Ink) decides, else 12 at 12 fps.
    static func timing(_ layers: [LookLayer], spec: LookSpec = .shared) -> (frames: Int, fps: Int) {
        for l in layers.reversed() where l.enabled {
            guard let e = spec.effect(l.effect), e.motion_param != nil, e.moves(l) else { continue }
            let fps = Int(l.number("fps").rounded())
            return (max(2, min(36, fps * Int(l.number("seconds").rounded()))), max(1, fps))
        }
        return (frames, fps)
    }
    /// Long side of animated exports.
    static let maxSide = 1080
}
