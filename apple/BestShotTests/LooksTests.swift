import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import BestShot

final class LooksTests: XCTestCase {
    private var spec: LookSpec { .shared }

    // MARK: Spec

    func testSpecHasTheElevenEffectsWithSaneDefaults() {
        XCTAssertEqual(spec.effects.map(\.id), ["dither", "halftone", "risograph", "photocopy", "etching",
                                                "dot-matrix", "ascii", "two-ink", "crt", "glitch", "pixel-sort"])
        for e in spec.effects {
            XCTAssertFalse(e.params.isEmpty, e.id)
            for p in e.params {
                XCTAssertEqual(p.fitted(p.defaultValue), p.defaultValue, "\(e.id).\(p.id) default out of range")
                if p.isChoice { XCTAssertEqual(p.options?.count, p.option_titles?.count, "\(e.id).\(p.id)") }
            }
            for c in e.colors { XCTAssertTrue(LookHex.valid(c.default), "\(e.id).\(c.id)") }
        }
        XCTAssertEqual(Set(spec.effects.filter(\.isInkOnly).map(\.id)),
                       ["dither", "halftone", "dot-matrix", "ascii", "etching", "photocopy"])
        XCTAssertEqual(Set(spec.effects.filter(\.isAnimated).map(\.id)), ["crt", "glitch"])
    }

    func testBuiltInPresetsOnlyNameKnownEffectsAndParameters() {
        XCTAssertFalse(spec.built_in_presets.isEmpty)
        for preset in spec.built_in_presets {
            for layer in preset.layers {
                let e = spec.effect(layer.effect)
                XCTAssertNotNil(e, "\(preset.name): \(layer.effect)")
                let known = Set((e?.params.map(\.id) ?? []) + (e?.colors.map(\.id) ?? []))
                XCTAssertTrue(Set(layer.params.keys).isSubset(of: known), "\(preset.name): \(layer.params.keys)")
            }
        }
    }

    // MARK: Presets

    func testPresetRoundTripsInTheSharedFormat() throws {
        var layer = try XCTUnwrap(spec.effect("halftone")).layer()
        layer.params["cell"] = .number(12.5)
        layer.opacity = 0.5
        let preset = LookPreset(name: "Mine", layers: [layer])
        let data = try JSONEncoder().encode(preset)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let layers = try XCTUnwrap(json["layers"] as? [[String: Any]])
        XCTAssertEqual(layers.first?["effect"] as? String, "halftone")
        XCTAssertNil(layers.first?["id"], "the screen's id stays out of presets")
        let back = try JSONDecoder().decode(LookPreset.self, from: data)
        XCTAssertEqual(back.layers.first?.params, layer.params)
        XCTAssertEqual(back.layers.first?.opacity, 0.5)
    }

    func testReadingAPresetFillsDefaultsClampsAndKeepsUnknownEffects() throws {
        let json = """
        {"name":"Odd","layers":[{"effect":"dither","params":{"pixel":99,"algorithm":"nonsense","ink":"zz"}},
                                {"effect":"from-the-future","params":{"x":1}}]}
        """
        let preset = try JSONDecoder().decode(LookPreset.self, from: Data(json.utf8))
        let layers = preset.fittedLayers
        XCTAssertEqual(layers[0].number("pixel"), 12)
        XCTAssertEqual(layers[0].text("algorithm"), "floyd-steinberg")
        XCTAssertEqual(layers[0].text("ink"), "#1B1B1F")
        XCTAssertEqual(layers[0].params["contrast"], .number(0))
        XCTAssertEqual(layers[1].effect, "from-the-future")
        XCTAssertEqual(layers[1].params["x"], .number(1))
    }

    func testPresetStoreSavesReplacesAndDeletes() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "looks-tests-\(UUID().uuidString)"))
        let store = LookPresetStore(defaults: defaults)
        let layer = try XCTUnwrap(spec.effect("crt")).layer()
        store.add(LookPreset(name: "B", layers: [layer]))
        store.add(LookPreset(name: "a", layers: []))
        store.add(LookPreset(name: "b", layers: [layer, layer]))
        XCTAssertEqual(store.load().map(\.name), ["a", "b"])
        XCTAssertEqual(store.load().last?.layers.count, 2)
        store.delete(named: "a")
        XCTAssertEqual(store.load().map(\.name), ["b"])
    }

    // MARK: CPU stages

    func testBayerIsAPermutationOfSixtyFourLevels() {
        var seen = Set<Int>()
        for y in 0..<8 { for x in 0..<8 { seen.insert(Int(LookDither.bayer(x, y) * 64)) } }
        XCTAssertEqual(seen, Set(0..<64))
    }

    func testDitherUsesOnlyThePaletteAndKeepsTone() {
        for algorithm in ["floyd-steinberg", "atkinson", "ordered"] {
            var b = gradient(64, 16)
            let palette = LookDither.palette("ink-paper", ink: "#000000", paper: "#FFFFFF")
            LookDither.apply(&b, algorithm: algorithm, palette: palette, contrast: 0)
            var dark = 0
            for i in stride(from: 0, to: b.pixels.count, by: 4) {
                XCTAssertTrue(b.pixels[i] == 0 || b.pixels[i] == 255, algorithm)
                if b.pixels[i] == 0 { dark += 1 }
            }
            // A ramp from black to white comes out about half ink.
            XCTAssertEqual(Double(dark) / Double(64 * 16), 0.5, accuracy: 0.12, algorithm)
        }
        var c = gradient(32, 8)
        LookDither.apply(&c, algorithm: "floyd-steinberg", palette: LookDither.palette("cga", ink: "#000000", paper: "#FFFFFF"), contrast: 0)
        let cga: Set<[UInt8]> = [[0, 0, 0], [0x55, 0xFF, 0xFF], [0xFF, 0x55, 0xFF], [0xFF, 0xFF, 0xFF]]
        for i in stride(from: 0, to: c.pixels.count, by: 4) { XCTAssertTrue(cga.contains(Array(c.pixels[i..<(i + 3)]))) }
    }

    func testPixelSortSortsRunsInsideTheBandOnly() {
        var b = LookBitmap(width: 6, height: 1)
        let greys: [UInt8] = [200, 100, 150, 120, 10, 250]
        for (i, g) in greys.enumerated() { b.pixels[i * 4] = g; b.pixels[i * 4 + 1] = g; b.pixels[i * 4 + 2] = g }
        LookPixelSort.apply(&b, lower: 0.3, upper: 0.85, vertical: false, by: "brightness")
        XCTAssertEqual((0..<6).map { b.pixels[$0 * 4] }, [100, 120, 150, 200, 10, 250])
    }

    // MARK: Drawing

    func testEveryEffectDrawsAtTheSameSize() throws {
        try XCTSkipUnless(LookKernels.available, "Looks' kernels aren't in this test host")
        let photo = LooksDemo.testPhoto()
        let small = try resized(photo, 240, 180)
        for e in spec.effects {
            let out = try LookRenderer.shared.render(small, layers: [e.layer()], time: 0.5, animate: true)
            XCTAssertEqual(out.width, 240, e.id)
            XCTAssertEqual(out.height, 180, e.id)
            var changed = 0, total = 0
            for y in stride(from: 3, to: 180, by: 9) {
                for x in stride(from: 3, to: 240, by: 9) {
                    total += 1
                    if pixel(out, x, y) != pixel(small, x, y) { changed += 1 }
                }
            }
            XCTAssertGreaterThan(Double(changed) / Double(total), 0.05, "\(e.id) left the photo almost as it was")
        }
    }

    func testOpacityAndDisabledLayers() throws {
        try XCTSkipUnless(LookKernels.available)
        let small = try resized(LooksDemo.testPhoto(), 120, 90)
        var off = try XCTUnwrap(spec.effect("halftone")).layer()
        off.enabled = false
        let same = try LookRenderer.shared.render(small, layers: [off])
        XCTAssertEqual(pixel(same, 30, 30), pixel(small, 30, 30))
        var none = try XCTUnwrap(spec.effect("halftone")).layer()
        none.opacity = 0
        XCTAssertEqual(pixel(try LookRenderer.shared.render(small, layers: [none]), 30, 30), pixel(small, 30, 30))
    }

    func testInkOnlyMakesPaperClearAndInkSolid() throws {
        try XCTSkipUnless(LookKernels.available)
        let small = try resized(LooksDemo.testPhoto(), 200, 150)
        var dither = try XCTUnwrap(spec.effect("dither")).layer()
        dither.params["pixel"] = .number(1)
        let out = try LookRenderer.shared.render(small, layers: [dither], inkOnly: true)
        var alphas = Set<UInt8>()
        for y in stride(from: 0, to: 150, by: 7) { for x in stride(from: 0, to: 200, by: 7) { alphas.insert(pixel(out, x, y)[3]) } }
        XCTAssertTrue(alphas.contains(0) && alphas.contains(255), "\(alphas)")
        XCTAssertTrue(alphas.isSubset(of: [0, 255]), "dither ink only is a clean mask: \(alphas)")
    }

    // MARK: Levels

    func testLevelsDefaultsChangeNothing() throws {
        let p = LookLevels.points(black: 0, white: 100)
        XCTAssertEqual(p.black, 0)
        XCTAssertEqual(p.white, 1)
        for l in stride(from: 0.0, through: 1.0, by: 0.05) {
            XCTAssertEqual(LookLevels.tone(l, black: 0, white: 1, midtones: 1), l, accuracy: 1e-12)
        }
        let c = LookLevels.colour(0.8, 0.3, 0.1, black: 0, white: 1, midtones: 1)
        XCTAssertEqual(c.0, 0.8, accuracy: 1e-12); XCTAssertEqual(c.1, 0.3, accuracy: 1e-12); XCTAssertEqual(c.2, 0.1, accuracy: 1e-12)
        // A layer at its defaults, or saved before levels existed, has no levels step at all.
        let fresh = try XCTUnwrap(spec.effect("halftone")).layer()
        XCTAssertNil(LookLevels.of(fresh))
        let old = try JSONDecoder().decode(LookPreset.self, from: Data(#"{"name":"Old","layers":[{"effect":"halftone","params":{"cell":9}}]}"#.utf8))
        let fitted = try XCTUnwrap(old.fittedLayers.first)
        XCTAssertEqual(fitted.params["black_point"], .number(0))
        XCTAssertEqual(fitted.params["white_point"], .number(100))
        XCTAssertEqual(fitted.params["midtones"], .number(1))
        XCTAssertNil(LookLevels.of(fitted))
    }

    func testLevelsStretchBetweenThePointsAndClampOutside() {
        let p = LookLevels.points(black: 20, white: 80)
        XCTAssertEqual(LookLevels.tone(0.1, black: p.black, white: p.white, midtones: 1), 0)
        XCTAssertEqual(LookLevels.tone(0.2, black: p.black, white: p.white, midtones: 1), 0, "at the black point: full ink")
        XCTAssertEqual(LookLevels.tone(0.5, black: p.black, white: p.white, midtones: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LookLevels.tone(0.8, black: p.black, white: p.white, midtones: 1), 1, "at the white point: paper")
        XCTAssertEqual(LookLevels.tone(0.95, black: p.black, white: p.white, midtones: 1), 1)
        // Out-of-range points are clamped to 0...100.
        let wide = LookLevels.points(black: -30, white: 250)
        XCTAssertEqual(wide.black, 0); XCTAssertEqual(wide.white, 1)
        // Midtones bend the middle, never the ends.
        XCTAssertGreaterThan(LookLevels.tone(0.5, black: 0, white: 1, midtones: 2), 0.5)
        XCTAssertLessThan(LookLevels.tone(0.5, black: 0, white: 1, midtones: 0.5), 0.5)
        XCTAssertEqual(LookLevels.tone(1, black: 0, white: 1, midtones: 3), 1)
        XCTAssertEqual(LookLevels.tone(0, black: 0, white: 1, midtones: 3), 0)
        // The parameters clamp like any other.
        let param = spec.effect("dither")!.params.first { $0.id == "white_point" }!
        XCTAssertEqual(param.fitted(.number(140)), .number(100))
    }

    func testLevelsKeepAGapWhenBlackPassesWhite() {
        let crossed = LookLevels.points(black: 80, white: 40)
        XCTAssertEqual(crossed.black, 0.8, accuracy: 1e-12)
        XCTAssertEqual(crossed.white, 0.81, accuracy: 1e-12)
        let top = LookLevels.points(black: 100, white: 100)
        XCTAssertEqual(top.black, 0.99, accuracy: 1e-12)
        XCTAssertEqual(top.white, 1, accuracy: 1e-12)
        let bottom = LookLevels.points(black: 0, white: 0)
        XCTAssertEqual(bottom.white - bottom.black, 0.01, accuracy: 1e-12)
        // A hard threshold, but still a working one: no division by zero.
        XCTAssertEqual(LookLevels.tone(0.79, black: crossed.black, white: crossed.white, midtones: 1), 0)
        XCTAssertEqual(LookLevels.tone(0.82, black: crossed.black, white: crossed.white, midtones: 1), 1)
    }

    func testLevelsMoveColourToTheNewLuminanceKeepingHue() {
        func luma(_ c: (Double, Double, Double)) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
        let p = LookLevels.points(black: 10, white: 60)
        for c in [(0.8, 0.3, 0.1), (0.2, 0.5, 0.9), (0.05, 0.05, 0.3)] {
            let target = LookLevels.tone(luma(c), black: p.black, white: p.white, midtones: 1)
            let out = LookLevels.colour(c.0, c.1, c.2, black: p.black, white: p.white, midtones: 1)
            XCTAssertEqual(luma(out), target, accuracy: 1e-9)
            for v in [out.0, out.1, out.2] { XCTAssertTrue((0...1).contains(v)) }
        }
        let q = LookLevels.points(black: 10, white: 90)
        let red = LookLevels.colour(0.8, 0.2, 0.2, black: q.black, white: q.white, midtones: 1)
        XCTAssertGreaterThan(red.0, red.1, "still reddish")
    }

    func testOnlyScreeningEffectsHaveLevels() {
        let withLevels = Set(spec.effects.filter(\.hasLevels).map(\.id))
        XCTAssertEqual(withLevels, ["dither", "halftone", "risograph", "photocopy", "etching", "dot-matrix", "ascii", "two-ink"])
        for e in spec.effects {
            let ids = Set(e.params.map(\.id))
            XCTAssertEqual(LookLevels.ids.isSubset(of: ids), e.hasLevels, e.id)
            XCTAssertEqual(e.ownParams.count, e.params.count - (e.hasLevels ? 3 : 0), e.id)
        }
    }

    func testLevelsChangeTheRender() throws {
        try XCTSkipUnless(LookKernels.available)
        let ramp = try greyRamp(200, 60)
        // Halftone: with the white point at 50, the light half is bare paper.
        let plain = try XCTUnwrap(spec.effect("halftone")).layer()
        var white = plain
        white.params["white_point"] = .number(50)
        let a = try LookRenderer.shared.render(ramp, layers: [plain])
        let b = try LookRenderer.shared.render(ramp, layers: [white])
        let paper = [UInt8(0xF6), 0xF2, 0xE8]
        var dotsBefore = 0, dotsAfter = 0, differ = 0
        for y in stride(from: 2, to: 60, by: 2) {
            for x in stride(from: 130, to: 196, by: 2) {
                if Array(pixel(a, x, y).prefix(3)) != paper { dotsBefore += 1 }
                if Array(pixel(b, x, y).prefix(3)) != paper { dotsAfter += 1 }
            }
            for x in stride(from: 0, to: 200, by: 3) where pixel(a, x, y) != pixel(b, x, y) { differ += 1 }
        }
        XCTAssertGreaterThan(dotsBefore, 20, "the light half has dots at the defaults")
        XCTAssertEqual(dotsAfter, 0, "at or above the white point: paper, no dots")
        XCTAssertGreaterThan(differ, 100)
        // Dither: with the black point at 50, the dark half is solid ink.
        var dither = try XCTUnwrap(spec.effect("dither")).layer()
        dither.params["pixel"] = .number(1)
        dither.params["black_point"] = .number(50)
        let d = try LookRenderer.shared.render(ramp, layers: [dither])
        let ink = [UInt8(0x1B), 0x1B, 0x1F]
        for y in stride(from: 2, to: 60, by: 3) {
            for x in stride(from: 0, to: 90, by: 3) { XCTAssertEqual(Array(pixel(d, x, y).prefix(3)), ink, "(\(x), \(y))") }
        }
        // The defaults written out draw exactly as a layer without them.
        var explicit = plain
        explicit.params["black_point"] = .number(0)
        explicit.params["white_point"] = .number(100)
        explicit.params["midtones"] = .number(1)
        var bare = plain
        for id in LookLevels.ids { bare.params[id] = nil }
        let e1 = try LookRenderer.shared.render(ramp, layers: [explicit]), e2 = try LookRenderer.shared.render(ramp, layers: [bare])
        for x in stride(from: 0, to: 200, by: 5) { XCTAssertEqual(pixel(e1, x, 30), pixel(e2, x, 30)) }
    }

    func testHistogramSumsToOne() throws {
        let h = LookLevels.histogram(try greyRamp(200, 60))
        XCTAssertEqual(h.count, 64)
        XCTAssertEqual(h.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(h.filter { $0 > 0 }.count, 50, "a ramp fills most bins")
    }

    /// Black on the left to white on the right.
    private func greyRamp(_ w: Int, _ h: Int) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for x in 0..<w {
            let v = Double(x) / Double(w - 1)
            ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: h))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    // MARK: Two Ink

    func testSpotAreaFromToneAndColour() {
        func tone(_ l: Double, _ mode: String, _ t: Double) -> Double {
            LookTwoInk.spotWeight(l, l, l, tone: mode, threshold: t, colour: false, hue: 0, tolerance: 30)
        }
        XCTAssertEqual(tone(0.1, "dark", 30), 1); XCTAssertEqual(tone(0.2, "dark", 30), 1); XCTAssertEqual(tone(0.5, "dark", 30), 0)
        XCTAssertEqual(tone(0.9, "light", 70), 1); XCTAssertEqual(tone(0.5, "light", 70), 0)
        XCTAssertEqual(tone(0.1, "none", 30), 0)
        func colour(_ r: Double, _ g: Double, _ b: Double, tol: Double = 30) -> Double {
            LookTwoInk.spotWeight(r, g, b, tone: "none", threshold: 30, colour: true, hue: 0, tolerance: tol)
        }
        XCTAssertEqual(colour(0.9, 0.1, 0.1), 1, "red within the tolerance")
        XCTAssertEqual(colour(0.1, 0.8, 0.1), 0, "green isn't")
        XCTAssertEqual(colour(0.5, 0.5, 0.5), 0, "grey has no hue")
        let orange = colour(0.9, 0.5, 0.1, tol: 28)
        XCTAssertTrue(orange > 0 && orange < 1, "orange fades at the edge: \(orange)")
    }

    func testPaintAddsAndRemovesFromTheAutomaticArea() {
        XCTAssertEqual(LookTwoInk.combine(0, add: 1, remove: 0), 1)
        XCTAssertEqual(LookTwoInk.combine(1, add: 0, remove: 0.25), 0.75)
        XCTAssertEqual(LookTwoInk.combine(1, add: 0, remove: 1), 0, "the eraser of the automatic area")
        XCTAssertEqual(LookTwoInk.combine(0.3, add: 0.9, remove: 0), 0.9)
        var m = LooksMask(width: 40, height: 30)
        m.checkpoint()
        m.dab(x: 10, y: 10, radius: 4, soft: 0, tool: .add)
        XCTAssertEqual(m.add[10 * 40 + 10], 255)
        m.checkpoint()
        m.dab(x: 10, y: 10, radius: 4, soft: 0, tool: .remove)
        XCTAssertEqual(m.add[10 * 40 + 10], 0); XCTAssertEqual(m.remove[10 * 40 + 10], 255)
        m.undo()
        XCTAssertEqual(m.add[10 * 40 + 10], 255, "undo")
        var f = LooksMask(width: 40, height: 30)
        f.fill([CGPoint(x: 10, y: 5), CGPoint(x: 30, y: 5), CGPoint(x: 30, y: 25), CGPoint(x: 10, y: 25)], feather: 4, tool: .add)
        XCTAssertGreaterThan(f.add[15 * 40 + 20], 240, "inside a feathered rectangle")
        XCTAssertTrue(f.add[15 * 40 + 10] > 40 && f.add[15 * 40 + 10] < 220, "soft at its edge")
        let back = LooksMask.from(png: f.png()!, width: 40, height: 30)
        XCTAssertEqual(back?.add, f.add, "the PNG round trip")
        XCTAssertEqual(LookSpec.shared.effect("two-ink")?.params.first { $0.id == "mask" }?.fitted(.text("../x")), .text(""))
    }

    private func colours(_ image: CGImage) -> Set<[UInt8]> {
        var set = Set<[UInt8]>()
        for y in stride(from: 0, to: image.height, by: 3) { for x in stride(from: 0, to: image.width, by: 3) { set.insert(pixel(image, x, y)) } }
        return set
    }

    private func twoInk(_ params: [String: LookValue]) throws -> LookLayer {
        var l = try XCTUnwrap(spec.effect("two-ink")).layer()
        for (k, v) in params { l.params[k] = v }
        return l
    }

    func testTwoInkDrawsOnlyBlackRedAndPaper() throws {
        try XCTSkipUnless(LookKernels.available)
        let small = try resized(LooksDemo.testPhoto(), 240, 180)
        for alg in ["ordered", "floyd-steinberg", "atkinson"] {
            let out = try LookRenderer.shared.render(small, layers: [try twoInk(["algorithm": .text(alg), "spot_tone": .text("dark"), "spot_threshold": .number(40)])])
            let c = colours(out)
            XCTAssertTrue(c.isSubset(of: [[0, 0, 0, 255], [255, 0, 0, 255], [255, 255, 255, 255]]), "\(alg): \(c)")
            XCTAssertTrue(c.contains([255, 0, 0, 255]) && c.contains([0, 0, 0, 255]), "\(alg): both inks print")
            let keyed = try XCTUnwrap(LookTwoInk.keyImage(out))
            XCTAssertTrue(colours(keyed).isSubset(of: [[0, 0, 0, 0], [0, 0, 0, 255], [255, 0, 0, 255]]), "key colours: \(colours(keyed))")
        }
        let png = try LookExport.keysPNG(try LookRenderer.shared.render(small, layers: [try twoInk(["spot_tone": .text("dark")])]))
        XCTAssertTrue(LookExport.pngIsInk(png), "Quire's quire-ink=1 marker, as Ink only writes it")
        XCTAssertTrue(LookExport.pngHasText(png, "quire-keys"))
        XCTAssertEqual(LookExport.fileName(stem: "Beach", look: "Black and red", kind: .png, inkOnly: false, keys: true), "Beach-black-and-red.keys.png")
        // misregistration moves the spot layer
        let a = try LookRenderer.shared.render(small, layers: [try twoInk(["spot_tone": .text("dark"), "spot_threshold": .number(60), "misregistration": .number(0)])])
        let b = try LookRenderer.shared.render(small, layers: [try twoInk(["spot_tone": .text("dark"), "spot_threshold": .number(60), "misregistration": .number(3)])])
        let rowsA = (0..<45).flatMap { y in (0..<80).map { pixel(a, $0 * 3, y * 4) } }
        let rowsB = (0..<45).flatMap { y in (0..<80).map { pixel(b, $0 * 3, y * 4) } }
        XCTAssertNotEqual(rowsA, rowsB, "misregistration moves the spot layer")
    }

    func testPaintedMaskPrintsRedWhereItWasPainted() throws {
        try XCTSkipUnless(LookKernels.available)
        let small = try resized(LooksDemo.testPhoto(), 240, 180)
        var m = LooksMask(width: 60, height: 45)
        m.fill([CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 45), CGPoint(x: 0, y: 45)], feather: 0, tool: .add)
        let id = try LookMaskStore.save(m)
        XCTAssertFalse(id.isEmpty)
        XCTAssertNotNil(LookMaskStore.load(id, width: 10, height: 10))
        let out = try LookRenderer.shared.render(small, layers: [try twoInk(["mask": .text(id), "spot_fill": .text("solid")])])
        var leftRed = 0, rightRed = 0
        for y in stride(from: 0, to: 180, by: 4) {
            for x in stride(from: 0, to: 100, by: 4) where pixel(out, x, y) == [255, 0, 0, 255] { leftRed += 1 }
            for x in stride(from: 140, to: 240, by: 4) where pixel(out, x, y) == [255, 0, 0, 255] { rightRed += 1 }
        }
        XCTAssertGreaterThan(leftRed, 200, "the painted half is red")
        XCTAssertEqual(rightRed, 0, "the other half has none")
        XCTAssertEqual(try LookMaskStore.save(LooksMask(width: 4, height: 4)), "", "no paint, no mask")
    }

    func testTwoInkMotionLoopAndKeyGIF() throws {
        try XCTSkipUnless(LookKernels.available)
        let small = try resized(LooksDemo.testPhoto(), 160, 120)
        XCTAssertFalse(spec.effect("two-ink")!.moves(try twoInk([:])), "still by default")
        for motion in ["flicker", "embers", "snow", "shimmer"] {
            let l = try twoInk(["spot_tone": .text("dark"), "spot_threshold": .number(45), "motion": .text(motion), "fps": .number(8), "seconds": .number(2)])
            XCTAssertTrue(spec.effect("two-ink")!.moves(l))
            let timing = LookAnimation.timing([l])
            XCTAssertEqual(timing.frames, 16); XCTAssertEqual(timing.fps, 8)
            let frames = try (0..<timing.frames).map { i in
                try LookRenderer.shared.render(small, layers: [l], time: Double(i) / Double(timing.frames), animate: true)
            }
            let distinct = Set(frames.compactMap { $0.dataProvider?.data as Data? })
            XCTAssertGreaterThanOrEqual(distinct.count, 4, "\(motion): the frames move")
            let gif = LookKeyGIF.make(frames.compactMap(LookTwoInk.keyImage), delay: 1.0 / 8)
            let src = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(src), 16, "\(motion): every frame")
            XCTAssertEqual(Array(gif[13..<25]), [255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 0, 0], "palette: clear, black, red (and black padding)")
            XCTAssertTrue(LookExport.gifIsInk(gif), "Quire's quire-ink=1 comment, as Ink only writes it")
            for i in [0, 7, 15] {
                let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, i, nil))
                XCTAssertEqual(frame.width, 160); XCTAssertEqual(frame.height, 120)
                XCTAssertTrue(colours(frame).isSubset(of: [[0, 0, 0, 0], [0, 0, 0, 255], [255, 0, 0, 255]]), "\(motion) frame \(i): \(colours(frame))")
            }
            if motion == "flicker" {
                // the GIF decodes back to the same key pixels
                let first = try XCTUnwrap(LookTwoInk.keyImage(frames[0]))
                let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
                for k in 0..<30 { XCTAssertEqual(pixel(first, (k * 13) % 160, (k * 7) % 120), pixel(decoded, (k * 13) % 160, (k * 7) % 120)) }
                XCTAssertLessThan(gif.count, 200_000, "small")
            }
        }
    }

    // MARK: Files

    func testInkPNGCarriesTheMarkerAndStillDecodes() throws {
        let image = LooksDemo.testPhoto()
        let plain = try LookExport.png(image, inkOnly: false)
        let ink = try LookExport.png(image, inkOnly: true)
        XCTAssertFalse(LookExport.pngIsInk(plain))
        XCTAssertTrue(LookExport.pngIsInk(ink))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(ink as CFData, nil))
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil), "the chunk keeps the PNG valid")
        XCTAssertEqual(LookExport.fileName(stem: "Beach day", look: "Riso poster", kind: .png, inkOnly: true), "Beach-day-riso-poster.ink.png")
    }

    func testGIFLoopsWithEveryFrameAndInkMarker() throws {
        let frames = try (0..<4).map { _ in try resized(LooksDemo.testPhoto(), 60, 45) }
        let gif = try LookExport.gif(frames, delay: 1.0 / 12, inkOnly: true)
        XCTAssertTrue(LookExport.gifIsInk(gif))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 4)
        XCTAssertFalse(LookExport.gifIsInk(try LookExport.gif(frames, delay: 0.1, inkOnly: false)))
    }

    func testCRC32() {
        XCTAssertEqual(CRC32.checksum(Data("IEND".utf8)), 0xAE42_6082)
    }

    func testRisoProjectionsRebuildAnInk() {
        let p = LookRenderer.risoProjections(inks: ["#00FFFF", "#FFFF00"], density: 1)
        // Pure cyan ink (absorbs red) projects a red-absorbing darkness onto ink 1 only.
        let a = (1.0, 0.0, 0.0)
        let d1 = p[0].0 * a.0 + p[0].1 * a.1 + p[0].2 * a.2
        let d2 = p[1].0 * a.0 + p[1].1 * a.1 + p[1].2 * a.2
        XCTAssertEqual(d1, 1, accuracy: 0.06)
        XCTAssertEqual(d2, 0, accuracy: 0.06)
    }

    // MARK: Keys and session

    func testKeymap() {
        func k(_ key: KeyEquivalent, _ chars: String = "", _ mods: EventModifiers = []) -> LooksCommand? {
            LooksKeymap.command(key: key, characters: chars, modifiers: mods)
        }
        XCTAssertEqual(k("z", "z", .command), .undo)
        XCTAssertEqual(k("z", "Z", [.command, .shift]), .redo)
        XCTAssertEqual(k("c", "c", .command), .copy)
        XCTAssertEqual(k(.tab), .nextLayer)
        XCTAssertEqual(k(.upArrow, "", .option), .moveLayer(-1))
        XCTAssertEqual(k(.rightArrow, "", .shift), .adjust(10))
        XCTAssertEqual(k("1", "1"), .add(0))
        XCTAssertEqual(k("0", "0"), .add(9))
        XCTAssertEqual(k("\\", "\\"), .before(true))
        XCTAssertEqual(k("i", "i"), .inkOnly)
        XCTAssertEqual(k(.return), .save)
    }

    @MainActor
    func testSessionStackEditsUndoAndPresets() throws {
        let session = LooksSession()
        session.add("dither")
        session.add("crt")
        XCTAssertEqual(session.layers.map(\.effect), ["dither", "crt"])
        XCTAssertTrue(session.hasAnimated)
        XCTAssertFalse(session.canInkOnly, "CRT last: many colours")
        session.move(1, by: -1)
        XCTAssertEqual(session.layers.map(\.effect), ["crt", "dither"])
        XCTAssertTrue(session.canInkOnly)
        session.toggle(0)
        XCTAssertFalse(session.hasAnimated)
        session.beginDrag()
        session.set("pixel", .number(3), at: 1)
        session.set("pixel", .number(5), at: 1)
        session.endDrag()
        session.undo()
        XCTAssertEqual(session.layers[1].number("pixel"), 2, "a drag is one step")
        session.undo()
        XCTAssertTrue(session.layers[0].enabled)
        session.redo()
        XCTAssertFalse(session.layers[0].enabled)
        let terminal = try XCTUnwrap(session.builtIns.first { $0.name == "Terminal" })
        session.apply(terminal)
        XCTAssertEqual(session.presetName, "Terminal")
        XCTAssertEqual(session.layers.map(\.effect), ["ascii", "crt"])
        session.set("cell", .number(20), at: 0)
        XCTAssertNil(session.presetName, "changed, so it's no longer the preset")
        session.undo()
        session.undo()
        XCTAssertEqual(session.layers.map(\.effect), ["crt", "dither"])
    }

    @MainActor
    func testArrowKeysStepNumbersAndChoices() {
        let session = LooksSession()
        session.add("halftone")
        session.focusedParam = 0
        session.adjust(1)
        XCTAssertEqual(session.layers[0].number("cell"), 9.5)
        session.adjust(-100)
        XCTAssertEqual(session.layers[0].number("cell"), 3)
        session.focusedParam = 2
        session.adjust(1)
        XCTAssertEqual(session.layers[0].text("shape"), "line")
        session.focusedParam = 4 // after the effect's own: the levels
        session.adjust(10)
        XCTAssertEqual(session.layers[0].number("black_point"), 10)
        session.focusedParam = session.keyParams.count // past the parameters: opacity
        session.adjust(-2)
        XCTAssertEqual(session.layers[0].opacity, 0.9, accuracy: 0.001)
    }

    // MARK: Helpers

    private func gradient(_ w: Int, _ h: Int) -> LookBitmap {
        var b = LookBitmap(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let v = UInt8(Double(x) / Double(w - 1) * 255)
                let i = (y * w + x) * 4
                b.pixels[i] = v; b.pixels[i + 1] = v; b.pixels[i + 2] = v
            }
        }
        return b
    }

    private func resized(_ image: CGImage, _ w: Int, _ h: Int) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return px
    }
}
