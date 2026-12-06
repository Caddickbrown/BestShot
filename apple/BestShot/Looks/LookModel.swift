import CoreGraphics
import Foundation

// Looks: print and screen effects stacked as layers over a photo. The effect
// list, parameter names, ranges and defaults come from docs/looks-spec.json,
// bundled with the app and shared with Lokai, so a preset means the same in
// both. This file reads the spec and holds a stack of layers and the presets.

/// The shared spec, as bundled.
struct LookSpec: Decodable {
    let version: Int
    var effects: [LookEffect]
    let built_in_presets: [LookPreset]
    /// Levels (black point, white point, midtones), taken by effects marked `levels`.
    var levels: LookLevelsSpec? = nil

    init(version: Int, effects: [LookEffect], built_in_presets: [LookPreset], levels: LookLevelsSpec? = nil) {
        self.version = version
        self.effects = effects
        self.built_in_presets = built_in_presets
        self.levels = levels
        mergeLevels()
    }

    enum CodingKeys: String, CodingKey { case version, effects, built_in_presets, levels }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        effects = try c.decode([LookEffect].self, forKey: .effects)
        built_in_presets = try c.decodeIfPresent([LookPreset].self, forKey: .built_in_presets) ?? []
        levels = try c.decodeIfPresent(LookLevelsSpec.self, forKey: .levels)
        mergeLevels()
    }

    /// The levels parameters join the end of each levels effect's own, so
    /// defaults, clamping, presets and Reset treat them like any other.
    private mutating func mergeLevels() {
        guard let levels else { return }
        for i in effects.indices where effects[i].hasLevels {
            let own = Set(effects[i].params.map(\.id))
            effects[i].params += levels.params.filter { !own.contains($0.id) }
        }
    }

    func effect(_ id: String) -> LookEffect? { effects.first { $0.id == id } }

    /// Read once from the app bundle (or the test bundle's host).
    static let shared: LookSpec = {
        for bundle in [Bundle.main] + Bundle.allBundles {
            if let url = bundle.url(forResource: "looks-spec", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let spec = try? JSONDecoder().decode(LookSpec.self, from: data) {
                return spec
            }
        }
        return LookSpec(version: 1, effects: [], built_in_presets: [])
    }()
}

struct LookEffect: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let about: String
    var animated: Bool? = nil
    /// Two-colour (ink and paper): can be exported as Ink only.
    var ink_only: Bool? = nil
    /// Takes the shared levels step (black point, white point, midtones) first.
    var levels: Bool? = nil
    /// Draws in the key colours (#000000 ink, #FF0000 spot) on paper: Two Ink.
    var key_colours: Bool? = nil
    /// Moves when this choice isn't "none" (Two Ink's motion), with its own fps and seconds.
    var motion_param: String? = nil
    var params: [LookParam]
    let colors: [LookColour]

    var isAnimated: Bool { animated ?? false }
    var isInkOnly: Bool { ink_only ?? false }
    var hasLevels: Bool { levels ?? false }
    var isKeyColours: Bool { key_colours ?? false }

    /// Animated always (CRT, Glitch), or while its motion choice isn't "none".
    func moves(_ layer: LookLayer) -> Bool {
        if isAnimated { return true }
        guard let mp = motion_param else { return false }
        return (layer.params[mp]?.text ?? "none") != "none"
    }
    /// The effect's own parameters, without the levels ones.
    var ownParams: [LookParam] { params.filter { !LookLevels.ids.contains($0.id) } }

    /// A new layer of this effect with every value at its default.
    func layer() -> LookLayer {
        var values: [String: LookValue] = [:]
        for p in params { values[p.id] = p.defaultValue }
        for c in colors { values[c.id] = .text(c.default) }
        return LookLayer(effect: id, params: values)
    }
}

struct LookParam: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let type: String
    var min: Double? = nil
    var max: Double? = nil
    var step: Double? = nil
    var options: [String]? = nil
    var option_titles: [String]? = nil
    let `default`: LookValue

    var defaultValue: LookValue { `default` }
    var isChoice: Bool { type == "choice" }
    var isBool: Bool { type == "bool" }
    var isMask: Bool { type == "mask" }
    var isNumber: Bool { !isChoice && !isBool && !isMask }
    var range: ClosedRange<Double> { (min ?? 0)...(max ?? 1) }

    func title(ofOption option: String) -> String {
        guard let options, let i = options.firstIndex(of: option), let titles = option_titles, titles.indices.contains(i)
        else { return option }
        return titles[i]
    }

    /// A value fitted to this parameter: numbers clamped and stepped, choices kept to the list.
    func fitted(_ value: LookValue?) -> LookValue {
        switch (type, value) {
        case ("choice", .text(let s)?): return (options ?? []).contains(s) ? .text(s) : `default`
        case ("bool", .flag(let b)?): return .flag(b)
        case ("bool", .number(let n)?): return .flag(n != 0)
        case ("mask", .text(let s)?): return .text(LookMaskStore.validID(s) ? s : "")
        case ("mask", _): return .text("")
        case (_, .number(let n)?) where isNumber:
            var v = Swift.min(Swift.max(n, range.lowerBound), range.upperBound)
            if type == "int" { v = v.rounded() }
            return .number(v)
        default: return `default`
        }
    }

    /// A short reading of a value: "12 px", "45°", "0.35".
    func describe(_ value: LookValue) -> String {
        switch value {
        case .text(let s): return title(ofOption: s)
        case .flag(let b): return b ? "On" : "Off"
        case .number(let n):
            switch type {
            case "int": return "\(Int(n.rounded()))"
            case "deg": return "\(Int(n.rounded()))°"
            case "refpx": return n == n.rounded() ? "\(Int(n)) px" : String(format: "%.1f px", n)
            case "level": return "\(Int(n.rounded()))"
            default: return String(format: "%.2f", n)
            }
        }
    }
}

struct LookColour: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let `default`: String
}

/// A parameter's value: a number, an option id or colour (text), or a switch.
enum LookValue: Codable, Equatable, Hashable {
    case number(Double)
    case text(String)
    case flag(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b); return }
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        self = .text(try c.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e9 { try c.encode(Int(n)) } else { try c.encode(n) }
        case .text(let s): try c.encode(s)
        case .flag(let b): try c.encode(b)
        }
    }

    var number: Double? { if case .number(let n) = self { return n } else { return nil } }
    var text: String? { if case .text(let s) = self { return s } else { return nil } }
    var flag: Bool? {
        switch self {
        case .flag(let b): return b
        case .number(let n): return n != 0
        default: return nil
        }
    }
}

/// One effect in the stack. `id` is only for the screen; presets carry the rest.
struct LookLayer: Codable, Equatable, Identifiable {
    var id = UUID()
    var effect: String
    var enabled = true
    var opacity = 1.0
    var params: [String: LookValue]

    enum CodingKeys: String, CodingKey { case effect, enabled, opacity, params }

    init(effect: String, enabled: Bool = true, opacity: Double = 1, params: [String: LookValue]) {
        self.effect = effect
        self.enabled = enabled
        self.opacity = opacity
        self.params = params
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effect = try c.decode(String.self, forKey: .effect)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        params = try c.decodeIfPresent([String: LookValue].self, forKey: .params) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(effect, forKey: .effect)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(params, forKey: .params)
    }

    /// Missing values filled with defaults and every value fitted to its range
    /// (the spec's rule for reading a preset). Unknown effects are left alone.
    func fitted(_ spec: LookSpec = .shared) -> LookLayer {
        guard let e = spec.effect(effect) else { return self }
        var copy = self
        for p in e.params { copy.params[p.id] = p.fitted(params[p.id]) }
        for c in e.colors {
            let given = params[c.id]?.text ?? c.default
            copy.params[c.id] = .text(LookHex.valid(given) ? given.uppercased() : c.default)
        }
        copy.opacity = Swift.min(Swift.max(opacity, 0), 1)
        return copy
    }

    func number(_ key: String) -> Double {
        params[key]?.number ?? LookSpec.shared.effect(effect)?.params.first { $0.id == key }?.defaultValue.number ?? 0
    }
    func text(_ key: String) -> String {
        if let s = params[key]?.text { return s }
        let e = LookSpec.shared.effect(effect)
        return e?.params.first { $0.id == key }?.defaultValue.text ?? e?.colors.first { $0.id == key }?.default ?? ""
    }
    func flag(_ key: String) -> Bool {
        params[key]?.flag ?? LookSpec.shared.effect(effect)?.params.first { $0.id == key }?.defaultValue.flag ?? false
    }
}

/// The spec's `levels` block.
struct LookLevelsSpec: Decodable, Equatable {
    var min_gap: Double? = nil
    let params: [LookParam]
}

/// Levels: the layer's input shaped before it's dithered, screened or
/// thresholded (docs/looks-spec.json, `levels`). Tones at or below the black
/// point become full ink, at or above the white point paper, stretched
/// linearly between and bent by the midtones power. Colour moves to the new
/// luminance keeping its hue. The defaults change nothing.
enum LookLevels {
    static let ids: Set<String> = ["black_point", "white_point", "midtones"]
    static let defaultBlack = 0.0, defaultWhite = 100.0, defaultMidtones = 1.0
    /// Smallest gap kept between the points, in 0...100.
    static var minGap: Double { LookSpec.shared.levels?.min_gap ?? 1 }

    /// The two points as 0...1, clamped, with at least `gap` (0...100) between them.
    static func points(black: Double, white: Double, gap: Double = minGap) -> (black: Double, white: Double) {
        let g = min(max(gap, 0.01), 100) / 100
        var b = min(max(black.isFinite ? black : defaultBlack, 0), 100) / 100
        var w = min(max(white.isFinite ? white : defaultWhite, 0), 100) / 100
        if w - b < g {
            w = b + g
            if w > 1 { w = 1; b = 1 - g }
        }
        return (b, w)
    }

    /// A luminance through the levels (points as 0...1 from `points`).
    static func tone(_ l: Double, black b: Double, white w: Double, midtones: Double) -> Double {
        let t = min(max((l - b) / max(w - b, 1e-6), 0), 1)
        let gamma = midtones.isFinite && midtones > 0 ? midtones : 1
        return gamma == 1 ? t : pow(t, 1 / gamma)
    }

    /// A colour (sRGB 0...1) moved to its new luminance, hue kept.
    static func colour(_ r: Double, _ g: Double, _ bl: Double, black b: Double, white w: Double, midtones: Double) -> (Double, Double, Double) {
        let l = 0.2126 * r + 0.7152 * g + 0.0722 * bl
        let n = tone(l, black: b, white: w, midtones: midtones)
        if n >= l {
            let k = l < 1 ? (n - l) / (1 - l) : 0
            return (r + (1 - r) * k, g + (1 - g) * k, bl + (1 - bl) * k)
        }
        let k = l > 0 ? n / l : 0
        return (r * k, g * k, bl * k)
    }

    /// The layer's levels as (black, white, midtones) with the points 0...1,
    /// or nil when its effect has none or they're at the defaults.
    static func of(_ layer: LookLayer, spec: LookSpec = .shared) -> (black: Double, white: Double, midtones: Double)? {
        guard spec.effect(layer.effect)?.hasLevels == true else { return nil }
        let black = layer.params["black_point"]?.number ?? defaultBlack
        let white = layer.params["white_point"]?.number ?? defaultWhite
        let mid = layer.params["midtones"]?.number ?? defaultMidtones
        if black <= 0, white >= 100, abs(mid - 1) < 1e-9 { return nil }
        let p = points(black: black, white: white)
        return (p.black, p.white, mid > 0 ? mid : 1)
    }

    /// Share of pixels in each of `bins` luminance bins (sum 1), from a small copy.
    static func histogram(_ image: CGImage, bins: Int = 64) -> [Double] {
        let side = 160
        let scale = Double(side) / Double(max(image.width, image.height, 1))
        let w = max(1, Int(Double(image.width) * min(scale, 1))), h = max(1, Int(Double(image.height) * min(scale, 1)))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        var counts = [Double](repeating: 0, count: max(bins, 1))
        guard drawn else { return counts }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let l = (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255
            counts[min(counts.count - 1, Int(l * Double(counts.count)))] += 1
        }
        let total = counts.reduce(0, +)
        return total > 0 ? counts.map { $0 / total } : counts
    }
}

/// A named stack of layers, in the shared preset format.
struct LookPreset: Codable, Equatable, Identifiable {
    var name: String
    var version = 1
    var layers: [LookLayer]

    var id: String { name }

    enum CodingKeys: String, CodingKey { case name, version, layers }

    init(name: String, version: Int = 1, layers: [LookLayer]) {
        self.name = name
        self.version = version
        self.layers = layers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        layers = try c.decodeIfPresent([LookLayer].self, forKey: .layers) ?? []
    }

    /// The layers ready to use: fitted, each with a fresh id.
    var fittedLayers: [LookLayer] {
        layers.map { layer in
            var l = layer.fitted()
            l.id = UUID()
            return l
        }
    }
}

/// Saved presets, in BestShot's settings (UserDefaults) under `looks.presets`.
struct LookPresetStore {
    static let key = "looks.presets"
    var defaults: UserDefaults = .standard

    func load() -> [LookPreset] {
        guard let data = defaults.data(forKey: Self.key),
              let presets = try? JSONDecoder().decode([LookPreset].self, from: data)
        else { return [] }
        return presets
    }

    func save(_ presets: [LookPreset]) {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: Self.key) }
    }

    /// Saved under its name: one with the same name is replaced.
    @discardableResult
    func add(_ preset: LookPreset) -> [LookPreset] {
        var all = load().filter { $0.name.caseInsensitiveCompare(preset.name) != .orderedSame }
        all.append(preset)
        all.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save(all)
        return all
    }

    @discardableResult
    func delete(named name: String) -> [LookPreset] {
        let all = load().filter { $0.name != name }
        save(all)
        return all
    }
}

enum LookHex {
    static func valid(_ s: String) -> Bool {
        let d = s.hasPrefix("#") ? String(s.dropFirst()) : s
        return d.count == 6 && UInt32(d, radix: 16) != nil
    }

    /// sRGB components 0...1.
    static func rgb(_ s: String) -> (Double, Double, Double) {
        let d = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard d.count == 6, let v = UInt32(d, radix: 16) else { return (0, 0, 0) }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func string(_ r: Double, _ g: Double, _ b: Double) -> String {
        func byte(_ v: Double) -> Int { Int((Swift.max(0, Swift.min(1, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
