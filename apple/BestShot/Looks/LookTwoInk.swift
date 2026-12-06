import CoreGraphics
import Foundation

// Two Ink (Dan, 6 Dec 2026): a black and red print in the key colours #000000
// (ink) and #FF0000 (spot) on paper, for Quire, which maps black to its ink and
// red to its accent. The spot area comes from Tone (darkest or lightest past a
// threshold), Colour (a hue within a tolerance) and Paint (a mask, red adds,
// green removes): m = clamp(max(tone, colour, add) - remove, 0, 1). Each layer is
// dithered on its own on cells of `pixel` size (Bayer offset by 4 cells, or
// error diffusion run from the other side), the spot layer moved by
// misregistration, ink printed over spot. Motion: flicker, embers, snow,
// shimmer. The same rules as Lokai's kiln/looks_fx.py (docs/looks-spec.json).

enum LookTwoInk {
    static let paper: (UInt8, UInt8, UInt8) = (255, 255, 255)

    /// The automatic spot weight of one colour (sRGB 0...1) from Tone and Colour.
    static func spotWeight(_ r: Double, _ g: Double, _ b: Double, tone: String, threshold: Double, colour: Bool,
                           hue: Double, tolerance: Double, jitter: Double = 0) -> Double {
        let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
        var w = 0.0
        let thr = threshold / 100 + jitter
        if tone == "dark" { w = max(w, min(max((thr - l) / 0.03 + 0.5, 0), 1)) }
        if tone == "light" { w = max(w, min(max((l - thr) / 0.03 + 0.5, 0), 1)) }
        if colour {
            let (h, s) = hueSat(r, g, b)
            var d = abs(h * 360 - hue)
            d = min(d, 360 - d)
            let cw = min(max((tolerance - d) / 6 + 1, 0), 1) * min(max((s - 0.12) / 0.06, 0), 1)
            w = max(w, cw)
        }
        return w
    }

    /// HSV hue (0..<1) and saturation.
    static func hueSat(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        let s = mx > 1e-6 ? d / mx : 0
        guard d > 1e-6 else { return (0, s) }
        var h: Double
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6); if h < 0 { h += 6 } }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        return (h / 6, s)
    }

    /// m = clamp(max(auto, add) - remove, 0, 1).
    static func combine(_ auto: Double, add: Double, remove: Double) -> Double { min(max(max(auto, add) - remove, 0), 1) }

    /// A small repeatable random source (exact patterns needn't match Lokai's).
    struct Random {
        var state: UInt64
        init(_ seeds: Int...) { state = seeds.reduce(UInt64(0x9E37_79B9_7F4A_7C15)) { ($0 ^ UInt64(bitPattern: Int64($1))) &* 0xBF58_476D_1CE4_E5B9 } }
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }

    typealias Spread = (dx: Int, dy: Int, k: Double)
    static let atkinson: [Spread] = [(1, 0, 0.125), (2, 0, 0.125), (-1, 1, 0.125), (0, 1, 0.125), (1, 1, 0.125), (0, 2, 0.125)]
    static let floydSteinberg: [Spread] = [(1, 0, 0.4375), (-1, 1, 0.1875), (0, 1, 0.3125), (1, 1, 0.0625)]

    /// Where a layer prints, for its density per cell: ordered Bayer at a cell
    /// offset, or error diffusion (from the right when `flip`).
    static func dots(_ density: [Double], _ w: Int, _ h: Int, algorithm: String, offset: (Int, Int) = (0, 0),
                     flip: Bool = false, noise: [Double]? = nil) -> [Bool] {
        var on = [Bool](repeating: false, count: w * h)
        if algorithm == "ordered" {
            for y in 0..<h { for x in 0..<w { on[y * w + x] = density[y * w + x] > LookDither.bayer(x + offset.0, y + offset.1) } }
            return on
        }
        var v = density
        if let noise { for i in 0..<v.count { v[i] += noise[i] } }
        let kernel = algorithm == "atkinson" ? Self.atkinson : Self.floydSteinberg
        for y in 0..<h {
            for xi in 0..<w {
                let x = flip ? w - 1 - xi : xi
                let i = y * w + x
                let old = min(max(v[i], -0.25), 1.25)
                let q = old > 0.5
                on[i] = q
                let err = old - (q ? 1 : 0)
                for (dx, dy, k) in kernel {
                    let nx = x + (flip ? -dx : dx), ny = y + dy
                    if nx >= 0, nx < w, ny < h { v[ny * w + nx] += err * k }
                }
            }
        }
        return on
    }

    /// The two dithered layers at cell resolution: (ink, spot).
    static func cells(_ small: LookBitmap, layer l: LookLayer, mask: LooksMask?, t: Double, animate: Bool, frame: Int) -> ([Bool], [Bool]) {
        let w = small.width, h = small.height, n = w * h
        let motion = animate ? l.text("motion") : "none"
        var frng = Random(11, frame)
        let jitter = motion == "flicker" ? (frng.next() - 0.5) * 0.08 : 0
        let tone = l.text("spot_tone"), thr = l.number("spot_threshold"), colour = l.flag("spot_colour")
        let hue = l.number("spot_hue"), tol = l.number("spot_tolerance"), solid = l.text("spot_fill") == "solid"
        var ds = [Double](repeating: 0, count: n), di = ds, m = ds
        small.pixels.withUnsafeBufferPointer { px in
            for i in 0..<n {
                let r = Double(px[i * 4]) / 255
                let g = Double(px[i * 4 + 1]) / 255
                let b = Double(px[i * 4 + 2]) / 255
                let auto = spotWeight(r, g, b, tone: tone, threshold: thr, colour: colour, hue: hue, tolerance: tol, jitter: jitter)
                let added: Double = mask.map { Double($0.add[i]) / 255 } ?? 0
                let removed: Double = mask.map { Double($0.remove[i]) / 255 } ?? 0
                let mm = combine(auto, add: added, remove: removed)
                let lum: Double = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let d = 1 - lum
                m[i] = mm
                ds[i] = solid ? mm : mm * d
                di[i] = d * (1 - mm)
            }
        }
        if motion == "flicker" {
            // Blotchy per-frame density: coarse random cells, smoothly joined.
            let gw = w / 6 + 2, gh = h / 6 + 2
            let grid = (0..<(gw * gh)).map { _ in frng.next() }
            for y in 0..<h {
                for x in 0..<w {
                    let fx = Double(x) / 6, fy = Double(y) / 6
                    let x0 = min(Int(fx), gw - 2), y0 = min(Int(fy), gh - 2), tx = fx - Double(x0), ty = fy - Double(y0)
                    let a0: Double = grid[y0 * gw + x0], a1: Double = grid[y0 * gw + x0 + 1]
                    let b0: Double = grid[(y0 + 1) * gw + x0], b1: Double = grid[(y0 + 1) * gw + x0 + 1]
                    let top = a0 + (a1 - a0) * tx, bot = b0 + (b1 - b0) * tx
                    let n: Double = top + (bot - top) * ty
                    let i = y * w + x
                    ds[i] = min(max(ds[i] * (0.6 + 0.8 * n), 0), 1)
                }
            }
        }
        let alg = l.text("algorithm")
        let shift = motion == "shimmer" ? ((frame * 3) % 8, (frame * 5) % 8) : (0, 0)
        var ni: [Double]? = nil, ns: [Double]? = nil
        if motion == "shimmer" && alg != "ordered" {
            ni = (0..<n).map { _ in (frng.next() - 0.5) * 0.12 }
            ns = (0..<n).map { _ in (frng.next() - 0.5) * 0.12 }
        }
        var ink = dots(di, w, h, algorithm: alg, offset: shift, flip: false, noise: ni)
        var spot = dots(ds, w, h, algorithm: alg, offset: (shift.0 + 4, shift.1 + 4), flip: true, noise: ns)
        if motion == "embers" || motion == "snow" {
            var prng = Random(29, w, h)                      // the same particles every frame
            let inside = (0..<n).filter { m[$0] > 0.5 }
            if !inside.isEmpty {
                let count = min(240, max(4, Int(Double(inside.count) * 0.004)))
                let dir = motion == "embers" ? -1.0 : 1.0
                for _ in 0..<count {
                    let pick = inside[min(inside.count - 1, Int(prng.next() * Double(inside.count)))]
                    let phase = prng.next(), travel = (0.12 + prng.next() * 0.18) * Double(h), wob = 0.5 + prng.next() * 1.5
                    let life = (t + phase).truncatingRemainder(dividingBy: 1)
                    guard life < 0.9 else { continue }
                    let py = Int((Double(pick / w) + dir * travel * life).rounded())
                    let px = Int((Double(pick % w) + wob * sin(2 * .pi * (life * 2 + phase))).rounded())
                    guard py >= 0, py < h, px >= 0, px < w else { continue }
                    spot[py * w + px] = true
                    ink[py * w + px] = false
                }
            }
        }
        return (ink, spot)
    }

    /// The full-size picture: ink black over spot red over white paper.
    static func compose(ink: [Bool], spot: [Bool], cellsW: Int, cellsH: Int, width: Int, height: Int, misregistration: Double) -> LookBitmap {
        var out = LookBitmap(width: width, height: height)
        let dx = Int(misregistration.rounded()), dy = Int((misregistration * 0.6).rounded())
        out.pixels.withUnsafeMutableBufferPointer { px in
            for y in 0..<height {
                let cy = min(cellsH - 1, y * cellsH / height)
                let sy = min(cellsH - 1, max(0, y - dy) * cellsH / height)
                for x in 0..<width {
                    let cx = min(cellsW - 1, x * cellsW / width)
                    let sx = min(cellsW - 1, max(0, x - dx) * cellsW / width)
                    let o = (y * width + x) * 4
                    if ink[cy * cellsW + cx] {
                        px[o] = 0; px[o + 1] = 0; px[o + 2] = 0
                    } else if spot[sy * cellsW + sx] {
                        px[o] = 255; px[o + 1] = 0; px[o + 2] = 0
                    }
                    px[o + 3] = 255
                }
            }
        }
        return out
    }

    /// Key colours for Quire: paper transparent, #000000 and #FF0000 opaque (nearest of the three).
    static func keyImage(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return px.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<(w * h) {
                let r = Int(p[i * 4]), g = Int(p[i * 4 + 1]), b = Int(p[i * 4 + 2])
                let ir = 255 - r, ig = 255 - g, ib = 255 - b
                let gb: Int = g * g + b * b
                let dPaper: Int = ir * ir + ig * ig + ib * ib
                let dInk: Int = r * r + gb
                let dSpot: Int = ir * ir + gb
                if dPaper <= dInk && dPaper <= dSpot { p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0; p[i * 4 + 3] = 0 }
                else if dInk <= dSpot { p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0; p[i * 4 + 3] = 255 }
                else { p[i * 4] = 255; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0; p[i * 4 + 3] = 255 }
            }
            return ctx.makeImage()
        }
    }
}

/// A GIF of key-colour frames with a palette of exactly transparent, #000000 and #FF0000 (padded with black to the
/// four entries a GIF needs), looping, each frame replacing the last, with a quire-keys=1 comment. ImageIO's GIF
/// writer picks its own palette, so this writes the file itself (LZW, as GIF89a).
enum LookKeyGIF {
    static func make(_ frames: [CGImage], delay: Double) -> Data {
        guard let first = frames.first else { return Data() }
        let w = first.width, h = first.height
        var out = Data("GIF89a".utf8)
        func u16(_ v: Int) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        u16(w); u16(h)
        out.append(0xF1)          // global colour table, 8-bit colour resolution, 4 entries
        out.append(0); out.append(0)
        out.append(contentsOf: [255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 0, 0])
        out.append(contentsOf: [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00])    // loop forever
        let centis = max(2, Int((delay * 100).rounded()))
        for frame in frames {
            let idx = indices(frame, w, h)
            out.append(contentsOf: [0x21, 0xF9, 0x04, 0x09, UInt8(centis & 0xFF), UInt8(centis >> 8), 0x00, 0x00])   // disposal 2, transparent 0
            out.append(0x2C); u16(0); u16(0); u16(w); u16(h); out.append(0)
            out.append(2)          // LZW minimum code size
            let lzw = compress(idx)
            var i = 0
            while i < lzw.count {
                let n = min(255, lzw.count - i)
                out.append(UInt8(n)); out.append(contentsOf: lzw[i..<(i + n)])
                i += n
            }
            out.append(0)
        }
        let comment = Array("quire-keys=1".utf8)
        out.append(contentsOf: [0x21, 0xFE, UInt8(comment.count)] + comment + [0])
        out.append(0x3B)
        return out
    }

    /// 0 transparent, 1 black, 2 red.
    static func indices(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return (0..<(w * h)).map { i in px[i * 4 + 3] < 128 ? 0 : (px[i * 4] >= 128 ? 2 : 1) }
    }

    /// Variable-width LZW as GIF wants it (codes packed least significant bit first).
    static func compress(_ data: [UInt8]) -> [UInt8] {
        let minSize = 2, clear = 1 << minSize, end = clear + 1
        var size = minSize + 1, next = end + 1
        var table: [Int: Int] = [:]                 // (prefix << 8 | byte) -> code
        var out: [UInt8] = [], acc = 0, bits = 0
        func emit(_ code: Int) {
            acc |= code << bits; bits += size
            while bits >= 8 { out.append(UInt8(acc & 0xFF)); acc >>= 8; bits -= 8 }
        }
        emit(clear)
        guard var prefix = data.first.map(Int.init) else { emit(end); if bits > 0 { out.append(UInt8(acc & 0xFF)) }; return out }
        for byte in data.dropFirst() {
            let key = prefix << 8 | Int(byte)
            if let code = table[key] { prefix = code; continue }
            emit(prefix)
            if next < 4096 {
                table[key] = next
                next += 1
                if next > (1 << size) && size < 12 { size += 1 }
            } else {
                emit(clear)
                table.removeAll(keepingCapacity: true)
                size = minSize + 1; next = end + 1
            }
            prefix = Int(byte)
        }
        emit(prefix)
        emit(end)
        if bits > 0 { out.append(UInt8(acc & 0xFF)) }
        return out
    }
}
