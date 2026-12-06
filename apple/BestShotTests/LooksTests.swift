import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import BestShot

final class LooksTests: XCTestCase {
    private var spec: LookSpec { .shared }

    // MARK: Spec

    func testSpecHasTheTenEffectsWithSaneDefaults() {
        XCTAssertEqual(spec.effects.map(\.id), ["dither", "halftone", "risograph", "photocopy", "etching",
                                                "dot-matrix", "ascii", "crt", "glitch", "pixel-sort"])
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
        session.focusedParam = 4 // past the parameters: opacity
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
