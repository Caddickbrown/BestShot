// Looks: the Core Image kernels (compiled with -fcikernel). Positions are in
// pixels of the image being drawn; `unit` is pixels per reference pixel (the
// spec's refpx: short side / 1000), so noise and lines scale with the image.
// Colours arrive as sRGB values; the renderer's working space is sRGB too.

#include <metal_stdlib>
using namespace metal;
#include <CoreImage/CoreImage.h>

namespace looks {
    inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

    inline float hash(float2 p) {
        p = fract(p * float2(0.1031, 0.1030));
        p += dot(p, p.yx + 33.33);
        return fract((p.x + p.y) * p.x);
    }

    inline float hash3(float2 p, float seed) { return hash(p + float2(seed * 17.13, seed * 7.77)); }

    /// Smooth value noise: blotches rather than grains.
    inline float vnoise(float2 p, float seed) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash3(i, seed), b = hash3(i + float2(1, 0), seed);
        float c = hash3(i + float2(0, 1), seed), d = hash3(i + float2(1, 1), seed);
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    inline float2 rotate(float2 p, float a) {
        float c = cos(a), s = sin(a);
        return float2(c * p.x + s * p.y, -s * p.x + c * p.y);
    }

    inline float2 unrotate(float2 p, float a) { return rotate(p, -a); }

    /// One screen: how much of this pixel the dot, line or square of its cell covers.
    inline float screenCover(float2 pos, float cell, float angle, float darkness, int shape) {
        float2 g = rotate(pos, angle) / cell;
        float2 f = fract(g) - 0.5;
        float aa = 0.8 / cell;
        float d, r;
        if (shape == 1) {        // lines
            d = abs(f.y); r = 0.5 * darkness;
        } else if (shape == 2) { // squares
            d = max(abs(f.x), abs(f.y)); r = 0.5 * sqrt(darkness);
        } else {                 // dots
            d = length(f); r = 0.7071 * sqrt(darkness);
        }
        if (darkness <= 0.002) return 0.0;
        return 1.0 - smoothstep(r - aa, r + aa, d);
    }

    /// The source at the centre of this pixel's cell in a rotated grid.
    inline float4 cellSample(coreimage::sampler src, float2 pos, float cell, float angle) {
        float2 g = floor(rotate(pos, angle) / cell) + 0.5;
        return src.sample(src.transform(unrotate(g * cell, angle)));
    }
}

extern "C" { namespace coreimage {

using namespace looks;

/// Halftone. shape 0 dots, 1 lines, 2 squares; cmyk 0 ink on paper, 1 four screens.
float4 looksHalftone(sampler src, float cell, float angle, float shape, float cmyk, float4 ink, float4 paper, destination dest) {
    float2 pos = dest.coord();
    int sh = int(shape + 0.5);
    if (cmyk < 0.5) {
        float l = luma(cellSample(src, pos, cell, angle).rgb);
        float cover = screenCover(pos, cell, angle, 1.0 - l, sh);
        return float4(mix(paper.rgb, ink.rgb, cover), 1.0);
    }
    float aC = angle - 0.5236, aM = angle + 0.5236, aY = angle - 0.7854, aK = angle;
    float3 sc = cellSample(src, pos, cell, aC).rgb;
    float3 sm = cellSample(src, pos, cell, aM).rgb;
    float3 sy = cellSample(src, pos, cell, aY).rgb;
    float3 sk = cellSample(src, pos, cell, aK).rgb;
    float kC = 1.0 - max(sc.r, max(sc.g, sc.b));
    float kM = 1.0 - max(sm.r, max(sm.g, sm.b));
    float kY = 1.0 - max(sy.r, max(sy.g, sy.b));
    float k = 1.0 - max(sk.r, max(sk.g, sk.b));
    float c = (1.0 - sc.r - kC) / max(1.0 - kC, 0.001);
    float m = (1.0 - sm.g - kM) / max(1.0 - kM, 0.001);
    float y = (1.0 - sy.b - kY) / max(1.0 - kY, 0.001);
    float3 out = paper.rgb;
    out.r *= 1.0 - screenCover(pos, cell, aC, clamp(c, 0.0, 1.0), sh);
    out.g *= 1.0 - screenCover(pos, cell, aM, clamp(m, 0.0, 1.0), sh);
    out.b *= 1.0 - screenCover(pos, cell, aY, clamp(y, 0.0, 1.0), sh);
    // The black screen prints in the ink colour.
    out *= 1.0 - screenCover(pos, cell, aK, clamp(k, 0.0, 1.0), sh) * (1.0 - ink.rgb);
    return float4(out, 1.0);
}

/// Risograph: each ink's density is the darkness projected on it (p1..p3 are
/// the least-squares projections the renderer works out from the inks), offset
/// by misregistration, grained, then multiplied on the paper.
float4 looksRiso(sampler src, float4 ink1, float4 ink2, float4 ink3, float4 paper,
                 float4 p1, float4 p2, float4 p3, float inks, float misreg, float grain, float unit, destination dest) {
    float2 pos = dest.coord();
    float2 offs[3] = { float2(0.0, 0.0), float2(0.8, -0.6), float2(-0.5, 0.85) };
    float4 inkc[3] = { ink1, ink2, ink3 };
    float4 proj[3] = { p1, p2, p3 };
    float3 out = paper.rgb * (1.0 - 0.05 * grain * vnoise(pos / (unit * 40.0), 9.0));
    int n = int(inks + 0.5);
    for (int i = 0; i < 3; i++) {
        if (i >= n) break;
        float2 at = pos + offs[i] * misreg;
        float3 a = 1.0 - src.sample(src.transform(at)).rgb;
        float d = clamp(dot(a, proj[i].rgb), 0.0, 1.0);
        float g = hash3(floor(pos / max(unit * 1.4, 1.0)), float(i) + 1.0);
        float blotch = vnoise(pos / (unit * 18.0), float(i) + 3.0);
        float speckled = step(g, d * (0.85 + 0.3 * blotch));
        d = mix(d, speckled, grain);
        out *= 1.0 - d * (1.0 - inkc[i].rgb);
    }
    return float4(out, 1.0);
}

/// Photocopy: hard toner over a threshold, with speckle, dropouts, roller
/// streaks and darker edges.
float4 looksPhotocopy(sampler src, float threshold, float contrast, float noise, float streaks,
                      float4 ink, float4 paper, float2 size, float unit, destination dest) {
    float2 pos = dest.coord();
    float l = luma(src.sample(src.transform(pos)).rgb);
    l += (vnoise(pos / (unit * 30.0), 2.0) - 0.5) * 0.12 * noise;
    float w = (1.0 - contrast) * 0.45 + 0.015;
    float cover = 1.0 - smoothstep(threshold - w, threshold + w, l);
    float2 grainCell = floor(pos / max(unit * 1.2, 1.0));
    float speck = step(1.0 - noise * 0.05, hash3(grainCell, 4.0));
    float drop = step(1.0 - noise * 0.18, hash3(grainCell, 5.0));
    cover = max(cover, speck) * (1.0 - drop * 0.7);
    float column = floor(pos.x / max(unit * 2.5, 1.0));
    float streak = step(1.0 - streaks * 0.06, hash3(float2(column, 0.0), 6.0));
    float fade = 0.4 + 0.6 * vnoise(float2(column, pos.y / (unit * 120.0)), 7.0);
    cover = max(cover, streak * fade * 0.75);
    float2 e = min(pos, size - pos) / (unit * 60.0);
    float edge = 1.0 - smoothstep(0.0, 1.0, min(e.x, e.y));
    cover = max(cover, edge * streaks * 0.5 * (0.6 + 0.4 * hash3(grainCell, 8.0)));
    return float4(mix(paper.rgb, ink.rgb, clamp(cover, 0.0, 1.0)), 1.0);
}

/// Etching: up to four sets of hatching, each a further 45° round and starting
/// at a darker tone, lines swelling with the shade.
float4 looksEtching(sampler src, float spacing, float angle, float layers, float weight,
                    float4 ink, float4 paper, destination dest) {
    float2 pos = dest.coord();
    float dark = 1.0 - luma(src.sample(src.transform(pos)).rgb);
    int n = int(layers + 0.5);
    float cover = 0.0;
    for (int k = 0; k < 4; k++) {
        if (k >= n) break;
        float start = 0.08 + float(k) * 0.8 / float(n);
        float amount = clamp((dark - start) / max(1.0 - start, 0.05) * 1.6, 0.0, 1.0);
        if (amount <= 0.0) continue;
        float2 r = rotate(pos, angle + float(k) * 0.7854);
        float u = r.y / spacing + 0.12 * sin(r.x / (spacing * 7.0) + float(k));
        float f = abs(fract(u) - 0.5);
        float half_w = 0.5 * weight * amount;
        float aa = 0.7 / spacing;
        cover = max(cover, 1.0 - smoothstep(half_w - aa, half_w + aa, 0.5 - f));
    }
    return float4(mix(paper.rgb, ink.rgb, cover), 1.0);
}

/// Dot Matrix: a grid of round lamps lit in steps.
float4 looksDotMatrix(sampler src, float dotSize, float gap, float levels, float source,
                      float4 ink, float4 paper, destination dest) {
    float2 pos = dest.coord();
    float2 cellIndex = floor(pos / dotSize);
    float3 c = src.sample(src.transform((cellIndex + 0.5) * dotSize)).rgb;
    float steps = max(levels - 1.0, 1.0);
    float3 lamp;
    if (source > 0.5) {
        lamp = floor(c * steps + 0.5) / steps;
    } else {
        float q = floor(luma(c) * steps + 0.5) / steps;
        lamp = mix(mix(paper.rgb, ink.rgb, 0.08), ink.rgb, q);
    }
    float2 f = fract(pos / dotSize) - 0.5;
    float r = 0.5 * (1.0 - gap);
    float aa = 0.9 / dotSize;
    float cover = 1.0 - smoothstep(r - aa, r + aa, length(f));
    return float4(mix(paper.rgb, lamp, cover), 1.0);
}

/// ASCII: one glyph per cell from an atlas of `count` glyphs, lightest first,
/// each tile tileSize pixels.
float4 looksAscii(sampler src, sampler atlas, float cellH, float count, float2 tileSize, float source, float invert,
                  float4 ink, float4 paper, destination dest) {
    float2 pos = dest.coord();
    float2 cell = float2(cellH * 0.6, cellH);
    float2 index = floor(pos / cell);
    float3 c = src.sample(src.transform((index + 0.5) * cell)).rgb;
    float l = luma(c);
    float density = invert > 0.5 ? l : 1.0 - l;
    float glyph = min(floor(density * count), count - 1.0);
    float2 uv = fract(pos / cell);
    float2 at = float2((glyph + uv.x) * tileSize.x, uv.y * tileSize.y);
    float cover = atlas.sample(atlas.transform(at)).a;
    float3 mark = source > 0.5 ? c : ink.rgb;
    return float4(mix(paper.rgb, mark, cover), 1.0);
}

/// CRT: curve, fringe, scanlines over an aperture mask, glow, dark edge, and
/// (animated only) flicker with a rolling bar.
float4 looksCRT(sampler src, sampler glow, float2 size, float scanlines, float curvature, float aberration,
                float glowAmount, float flicker, float time, float animate, float4 bezel, float unit, destination dest) {
    float2 pos = dest.coord();
    float2 uv = pos / size;
    float2 c = uv * 2.0 - 1.0;
    float k = curvature * 0.22;
    float2 cc = c * (1.0 + k * dot(c, c));
    float edgeAA = 2.0 / min(size.x, size.y);
    float inside = (1.0 - smoothstep(1.0 - edgeAA, 1.0, abs(cc.x))) * (1.0 - smoothstep(1.0 - edgeAA, 1.0, abs(cc.y)));
    float2 p = (cc * 0.5 + 0.5) * size;
    float2 dir = cc * aberration;
    float r = src.sample(src.transform(p + dir)).r;
    float g = src.sample(src.transform(p)).g;
    float b = src.sample(src.transform(p - dir)).b;
    float3 col = float3(r, g, b);
    float3 bloom = glow.sample(glow.transform(p)).rgb;
    col = 1.0 - (1.0 - col) * (1.0 - bloom * glowAmount * 0.75);
    float period = max(3.0 * unit, 2.0);
    float s = 0.5 + 0.5 * cos(6.28318 * p.y / period);
    col *= 1.0 - scanlines * 0.55 * (1.0 - s);
    int m = int(fmod(floor(p.x / max(unit, 1.0)), 3.0));
    float3 mask = float3(m == 0 ? 1.0 : 0.72, m == 1 ? 1.0 : 0.72, m == 2 ? 1.0 : 0.72);
    col *= mix(float3(1.0), mask, scanlines * 0.45);
    col *= 1.0 + scanlines * 0.18;
    float v = dot(cc, cc);
    col *= 1.0 - 0.28 * v * v * (0.4 + curvature);
    if (animate > 0.5) {
        float f = 1.0 - flicker * 0.12 * (0.5 + 0.5 * sin(time * 6.28318 * 3.0 + 1.3));
        float bar = exp(-pow((uv.y - (1.0 - fract(time))) * 7.0, 2.0)) * flicker * 0.18;
        col = col * f + bar;
    }
    return float4(mix(bezel.rgb, clamp(col, 0.0, 1.0), inside), 1.0);
}

/// Glitch: bands slip sideways, channels split, some blocks lose bits.
float4 looksGlitch(sampler src, float2 size, float amount, float block, float split, float seed, destination dest) {
    float2 pos = dest.coord();
    float band = floor(pos.y / block);
    float thin = floor(pos.y / max(block * 0.29, 1.0));
    float shift = 0.0;
    float active = step(hash3(float2(band, 1.0), seed), amount * 0.55);
    shift += active * (hash3(float2(band, 2.0), seed) - 0.5) * size.x * 0.22 * amount;
    float jitter = step(hash3(float2(thin, 3.0), seed), amount * 0.3);
    shift += jitter * (hash3(float2(thin, 4.0), seed) - 0.5) * block * 2.5;
    float x = pos.x + shift;
    x = x - size.x * floor(x / size.x);
    float sp = split * (1.0 + active * 1.5);
    float r = src.sample(src.transform(float2(x + sp, pos.y))).r;
    float g = src.sample(src.transform(float2(x, pos.y))).g;
    float b = src.sample(src.transform(float2(x - sp, pos.y))).b;
    float3 col = float3(r, g, b);
    float2 blockIndex = floor(float2(x / (block * 2.0), pos.y / block));
    float crush = step(hash3(blockIndex, seed + 11.0), amount * 0.12);
    if (crush > 0.5) {
        col = floor(col * 3.0 + 0.5) / 3.0;
        if (hash3(blockIndex, seed + 12.0) > 0.5) col = col.brg;
    }
    return float4(col, 1.0);
}

/// Levels (the spec's `levels`): luminance through black and white points
/// (0...1, gap already kept) and a midtones power; colour follows, hue kept.
float4 looksLevels(sample_t s, float black, float white, float midtones) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float l = luma(c);
    float t = clamp((l - black) / max(white - black, 1e-6), 0.0, 1.0);
    float n = pow(t, 1.0 / max(midtones, 0.01));
    float3 o;
    if (n >= l) {
        o = c + (1.0 - c) * (l < 1.0 ? (n - l) / (1.0 - l) : 0.0);
    } else {
        o = c * (l > 0.0 ? n / l : 0.0);
    }
    return float4(o, s.a);
}

/// One layer's opacity: its output over its input.
float4 looksMix(sample_t below, sample_t above, float amount) {
    return mix(below, above, amount);
}

/// Ink only: how far each pixel is from paper towards ink becomes alpha, in black.
float4 looksInkMask(sample_t s, float4 ink, float4 paper, float lumaOnly) {
    float3 d = ink.rgb - paper.rgb;
    float len2 = dot(d, d);
    float a;
    if (lumaOnly > 0.5 || len2 < 0.0004) {
        a = 1.0 - luma(s.rgb);
    } else {
        a = dot(s.rgb - paper.rgb, d) / len2;
    }
    a = clamp(a, 0.0, 1.0);
    return float4(0.0, 0.0, 0.0, a);
}

}}
