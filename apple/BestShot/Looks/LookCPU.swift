import Foundation

// The two Looks that can't run a pixel at a time on the GPU: error diffusion
// passes each pixel's error to the next, and pixel sorting reorders runs.
// Both work on a packed RGBA8 buffer (sRGB, alpha last), in place.

struct LookBitmap {
    var width: Int
    var height: Int
    /// RGBA8, rows top to bottom, width * 4 bytes each.
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(width: Int, height: Int) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height * 4))
    }
}

enum LookDither {
    /// Palettes as sRGB 0...1. `byLuminance` palettes run dark to light and are
    /// matched on luminance; the others on nearest RGB.
    struct Palette {
        var colours: [(Double, Double, Double)]
        var byLuminance: Bool
    }

    static func palette(_ id: String, ink: String, paper: String) -> Palette {
        let i = LookHex.rgb(ink), p = LookHex.rgb(paper)
        func mixed(_ t: Double) -> (Double, Double, Double) {
            (i.0 + (p.0 - i.0) * t, i.1 + (p.1 - i.1) * t, i.2 + (p.2 - i.2) * t)
        }
        switch id {
        case "ink-paper-4": return Palette(colours: [i, mixed(1.0 / 3), mixed(2.0 / 3), p], byLuminance: true)
        case "gameboy": return Palette(colours: ["#0F380F", "#306230", "#8BAC0F", "#9BBC0F"].map(LookHex.rgb), byLuminance: true)
        case "cga": return Palette(colours: ["#000000", "#55FFFF", "#FF55FF", "#FFFFFF"].map(LookHex.rgb), byLuminance: false)
        case "full-colour-8":
            var all: [(Double, Double, Double)] = []
            for r in [0.0, 1.0] { for g in [0.0, 1.0] { for b in [0.0, 1.0] { all.append((r, g, b)) } } }
            return Palette(colours: all, byLuminance: false)
        default: return Palette(colours: [i, p], byLuminance: true)
        }
    }

    /// The 8×8 Bayer threshold at (x, y), 0..<1.
    static func bayer(_ x: Int, _ y: Int) -> Double {
        var v = 0
        var xx = x & 7, yy = y & 7
        // Bit-interleave (x xor y, y) reversed: the standard recursive matrix.
        for _ in 0..<3 {
            v = (v << 2) | (((xx ^ yy) & 1) << 1) | (yy & 1)
            xx >>= 1
            yy >>= 1
        }
        return (Double(v) + 0.5) / 64
    }

    /// Dithers `bitmap` in place: algorithm "floyd-steinberg", "atkinson" or "ordered".
    static func apply(_ bitmap: inout LookBitmap, algorithm: String, palette: Palette, contrast: Double) {
        let w = bitmap.width, h = bitmap.height
        guard w > 0, h > 0, !palette.colours.isEmpty else { return }
        let gain = 1 + contrast
        let n = palette.colours.count
        bitmap.pixels.withUnsafeMutableBufferPointer { px in
            if palette.byLuminance {
                // One channel of luminance, diffused; each level is a palette entry.
                var lum = [Double](repeating: 0, count: w * h)
                for i in 0..<(w * h) {
                    let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
                    lum[i] = (0.2126 * r + 0.7152 * g + 0.0722 * b - 0.5) * gain + 0.5
                }
                let levels = Double(n - 1)
                lum.withUnsafeMutableBufferPointer { l in
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x
                            var v = l[i]
                            if algorithm == "ordered" { v += (bayer(x, y) - 0.5) / levels }
                            let q = Swift.min(Swift.max((v * levels).rounded(), 0), levels)
                            let idx = Int(q)
                            if algorithm != "ordered" {
                                diffuse(l, x: x, y: y, w: w, h: h, error: v - q / levels, atkinson: algorithm == "atkinson")
                            }
                            let c = palette.colours[idx]
                            px[i * 4] = UInt8(c.0 * 255 + 0.5)
                            px[i * 4 + 1] = UInt8(c.1 * 255 + 0.5)
                            px[i * 4 + 2] = UInt8(c.2 * 255 + 0.5)
                            px[i * 4 + 3] = 255
                        }
                    }
                }
            } else {
                // Three channels diffused towards the nearest palette colour.
                var rgb = [Double](repeating: 0, count: w * h * 3)
                for i in 0..<(w * h) {
                    for c in 0..<3 { rgb[i * 3 + c] = (Double(px[i * 4 + c]) / 255 - 0.5) * gain + 0.5 }
                }
                rgb.withUnsafeMutableBufferPointer { v in
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x
                            var r = v[i * 3], g = v[i * 3 + 1], b = v[i * 3 + 2]
                            if algorithm == "ordered" {
                                let t = bayer(x, y) - 0.5
                                r += t; g += t; b += t
                            }
                            var best = 0
                            var bestD = Double.infinity
                            for (k, c) in palette.colours.enumerated() {
                                let d = (r - c.0) * (r - c.0) + (g - c.1) * (g - c.1) + (b - c.2) * (b - c.2)
                                if d < bestD { bestD = d; best = k }
                            }
                            let c = palette.colours[best]
                            if algorithm != "ordered" {
                                diffuse3(v, x: x, y: y, w: w, h: h, error: (r - c.0, g - c.1, b - c.2), atkinson: algorithm == "atkinson")
                            }
                            px[i * 4] = UInt8(c.0 * 255 + 0.5)
                            px[i * 4 + 1] = UInt8(c.1 * 255 + 0.5)
                            px[i * 4 + 2] = UInt8(c.2 * 255 + 0.5)
                            px[i * 4 + 3] = 255
                        }
                    }
                }
            }
        }
    }

    /// Floyd–Steinberg (7, 3, 5, 1 sixteenths) or Atkinson (six eighths).
    private static let fs: [(Int, Int, Double)] = [(1, 0, 7.0 / 16), (-1, 1, 3.0 / 16), (0, 1, 5.0 / 16), (1, 1, 1.0 / 16)]
    private static let atk: [(Int, Int, Double)] = [(1, 0, 0.125), (2, 0, 0.125), (-1, 1, 0.125), (0, 1, 0.125), (1, 1, 0.125), (0, 2, 0.125)]

    @inline(__always)
    private static func diffuse(_ l: UnsafeMutableBufferPointer<Double>, x: Int, y: Int, w: Int, h: Int, error: Double, atkinson: Bool) {
        for (dx, dy, k) in atkinson ? atk : fs {
            let nx = x + dx, ny = y + dy
            if nx >= 0, nx < w, ny < h { l[ny * w + nx] += error * k }
        }
    }

    @inline(__always)
    private static func diffuse3(_ v: UnsafeMutableBufferPointer<Double>, x: Int, y: Int, w: Int, h: Int,
                                 error: (Double, Double, Double), atkinson: Bool) {
        for (dx, dy, k) in atkinson ? atk : fs {
            let nx = x + dx, ny = y + dy
            if nx >= 0, nx < w, ny < h {
                let j = (ny * w + nx) * 3
                v[j] += error.0 * k
                v[j + 1] += error.1 * k
                v[j + 2] += error.2 * k
            }
        }
    }
}

enum LookPixelSort {
    /// The sort key of a pixel, 0...255: brightness (luminance), hue or saturation.
    @inline(__always)
    static func key(_ r: UInt8, _ g: UInt8, _ b: UInt8, by: String) -> Int {
        let rf = Int(r), gf = Int(g), bf = Int(b)
        switch by {
        case "hue":
            let mx = max(rf, gf, bf), mn = min(rf, gf, bf)
            guard mx != mn else { return 0 }
            let d = Double(mx - mn)
            var h: Double
            if mx == rf { h = Double(gf - bf) / d } else if mx == gf { h = 2 + Double(bf - rf) / d } else { h = 4 + Double(rf - gf) / d }
            h = (h < 0 ? h + 6 : h) / 6
            return min(255, Int(h * 255))
        case "saturation":
            let mx = max(rf, gf, bf), mn = min(rf, gf, bf)
            return mx == 0 ? 0 : (mx - mn) * 255 / mx
        default:
            return (rf * 54 + gf * 183 + bf * 19) >> 8
        }
    }

    /// Sorts each run whose brightness lies in lower...upper, dark to light (a
    /// counting sort on an 8-bit key, so it's quick at any size).
    static func apply(_ bitmap: inout LookBitmap, lower: Double, upper: Double, vertical: Bool, by: String) {
        let w = bitmap.width, h = bitmap.height
        guard w > 0, h > 0 else { return }
        let lo = Int(min(lower, upper) * 255), hi = Int(max(lower, upper) * 255)
        let lines = vertical ? w : h, length = vertical ? h : w
        var run = [UInt32](repeating: 0, count: length)
        var keys = [Int](repeating: 0, count: length)
        var sorted = [UInt32](repeating: 0, count: length)
        var counts = [Int](repeating: 0, count: 257)
        bitmap.pixels.withUnsafeMutableBytes { raw in
            let px = raw.bindMemory(to: UInt32.self)
            for line in 0..<lines {
                func at(_ i: Int) -> Int { vertical ? i * w + line : line * w + i }
                var i = 0
                while i < length {
                    // Find a run inside the band of brightness.
                    func inBand(_ k: Int) -> Bool {
                        let p = px[at(k)]
                        let b = key(UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), by: "brightness")
                        return b >= lo && b <= hi
                    }
                    guard inBand(i) else { i += 1; continue }
                    var j = i
                    while j < length && inBand(j) { j += 1 }
                    let n = j - i
                    if n > 1 {
                        for k in 0..<257 { counts[k] = 0 }
                        for k in 0..<n {
                            let p = px[at(i + k)]
                            run[k] = p
                            let kk = key(UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), by: by)
                            keys[k] = kk
                            counts[kk + 1] += 1
                        }
                        for k in 1..<257 { counts[k] += counts[k - 1] }
                        for k in 0..<n {
                            sorted[counts[keys[k]]] = run[k]
                            counts[keys[k]] += 1
                        }
                        for k in 0..<n { px[at(i + k)] = sorted[k] }
                    }
                    i = j
                }
            }
        }
    }
}
