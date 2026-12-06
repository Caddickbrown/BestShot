import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// What Looks hands on: a PNG, an animated GIF or MP4 loop, the clipboard.
// "Ink only" files carry a marker Quire reads (a PNG tEXt chunk or a GIF
// comment, `quire-ink=1`) and end `.ink.png` / `.ink.gif` as well.

enum LookExport {
    enum Kind: String {
        case png, gif, mp4
        var type: UTType {
            switch self {
            case .png: return .png
            case .gif: return .gif
            case .mp4: return .mpeg4Movie
            }
        }
    }

    /// Where made files wait to be shared or saved; cleared as new ones are made.
    static var folder: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Looks", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// "Beach-zine.png", or "Beach-zine.ink.png" for ink only.
    static func fileName(stem: String, look: String, kind: Kind, inkOnly: Bool, keys: Bool = false) -> String {
        let clean: (String) -> String = { s in
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
            let kept = String(s.unicodeScalars.filter { allowed.contains($0) })
            return kept.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
        }
        let base = [clean(stem), clean(look.lowercased())].filter { !$0.isEmpty }.joined(separator: "-")
        return "\(base.isEmpty ? "Look" : base)\(keys ? ".keys" : inkOnly ? ".ink" : "").\(kind.rawValue)"
    }

    // MARK: PNG

    static func png(_ image: CGImage, inkOnly: Bool) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw LookRenderError.unreadable }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw LookRenderError.unreadable }
        return inkOnly ? markPNG(data as Data) : data as Data
    }

    static let inkKeyword = "quire-ink"
    /// Two Ink's key colours (black ink, red spot), which Quire maps to its ink and accent.
    static let keysKeyword = "quire-keys"

    /// A key-colour PNG: paper transparent, only #000000 and #FF0000, with Ink only's quire-ink=1 marker (Quire
    /// then draws black and grey in its ink and pure red in its accent) and quire-keys=1 as well.
    static func keysPNG(_ image: CGImage) throws -> Data {
        guard let keyed = LookTwoInk.keyImage(image) else { throw LookRenderError.unreadable }
        return markPNG(try png(keyed, inkOnly: true), keyword: keysKeyword)
    }

    /// Adds a tEXt chunk `quire-ink` (or another keyword) = `1` before IEND.
    static func markPNG(_ png: Data, keyword: String = inkKeyword) -> Data {
        var body = Data(keyword.utf8)
        body.append(0)
        body.append(contentsOf: Array("1".utf8))
        var chunk = Data()
        var length = UInt32(body.count).bigEndian
        chunk.append(Data(bytes: &length, count: 4))
        let typed = Data("tEXt".utf8) + body
        chunk.append(typed)
        var crc = CRC32.checksum(typed).bigEndian
        chunk.append(Data(bytes: &crc, count: 4))
        // IEND is the last 12 bytes: length (0), "IEND", CRC.
        guard png.count > 12, png.subdata(in: (png.count - 8)..<(png.count - 4)) == Data("IEND".utf8) else { return png }
        var out = png.prefix(png.count - 12)
        out.append(chunk)
        out.append(png.suffix(12))
        return Data(out)
    }

    /// True when a PNG carries the marker.
    static func pngIsInk(_ png: Data) -> Bool { pngHasText(png, inkKeyword) }

    static func pngHasText(_ png: Data, _ keyword: String) -> Bool {
        var i = 8
        let bytes = [UInt8](png)
        while i + 8 <= bytes.count {
            let len = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let type = String(bytes: bytes[(i + 4)..<(i + 8)], encoding: .ascii)
            if type == "tEXt", i + 8 + len <= bytes.count {
                let text = Array(bytes[(i + 8)..<(i + 8 + len)])
                if let zero = text.firstIndex(of: 0), String(bytes: text[..<zero], encoding: .isoLatin1) == keyword { return true }
            }
            i += 12 + len
        }
        return false
    }

    // MARK: GIF

    /// A looping GIF of the frames, `delay` seconds each.
    static func gif(_ frames: [CGImage], delay: Double, inkOnly: Bool) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil) else { throw LookRenderError.unreadable }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
        for frame in frames { CGImageDestinationAddImage(dest, inkOnly ? hardAlpha(frame) : frame, frameProps) }
        guard CGImageDestinationFinalize(dest) else { throw LookRenderError.unreadable }
        return inkOnly ? markGIF(data as Data) : data as Data
    }

    /// A comment extension `quire-ink=1`, before the trailer.
    static func markGIF(_ gif: Data) -> Data {
        guard gif.last == 0x3B else { return gif }
        let text = Array("\(inkKeyword)=1".utf8)
        var block: [UInt8] = [0x21, 0xFE, UInt8(text.count)]
        block += text
        block.append(0)
        var out = gif.dropLast()
        out.append(contentsOf: block)
        out.append(0x3B)
        return Data(out)
    }

    static func gifIsInk(_ gif: Data) -> Bool {
        let needle = Array("\(inkKeyword)=1".utf8)
        let bytes = [UInt8](gif)
        guard bytes.count > needle.count + 2 else { return false }
        for i in 0..<(bytes.count - needle.count - 2) where bytes[i] == 0x21 && bytes[i + 1] == 0xFE {
            if Array(bytes[(i + 3)..<min(bytes.count, i + 3 + needle.count)]) == needle { return true }
        }
        return false
    }

    /// GIF transparency is on or off: alpha at 50% or more becomes solid black.
    static func hardAlpha(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let made: CGImage? = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<(w * h) {
                let on: UInt8 = p[i * 4 + 3] >= 128 ? 255 : 0
                p[i * 4] = 0; p[i * 4 + 1] = 0; p[i * 4 + 2] = 0; p[i * 4 + 3] = on
            }
            return ctx.makeImage()
        }
        return made ?? image
    }

    // MARK: MP4

    /// The frames as an H.264 loop played `loops` times.
    static func mp4(_ frames: [CGImage], fps: Int, loops: Int, to url: URL) async throws {
        guard let first = frames.first else { return }
        try? FileManager.default.removeItem(at: url)
        let w = first.width & ~1, h = first.height & ~1
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LookRenderError.unreadable }
        writer.startSession(atSourceTime: .zero)
        var index = 0
        for _ in 0..<max(1, loops) {
            for frame in frames {
                while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
                guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? LookRenderError.unreadable }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { throw LookRenderError.unreadable }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) {
                    ctx.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
                index += 1
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? LookRenderError.unreadable }
    }

    // MARK: Clipboard

    /// Puts the file's bytes on the clipboard as its type (a PNG also as TIFF
    /// on the Mac for apps that only take that, unless it's ink only, whose
    /// marker only the PNG carries).
    @MainActor
    static func copy(_ data: Data, kind: Kind, inkOnly: Bool) {
        #if canImport(UIKit)
        UIPasteboard.general.setItems([[kind.type.identifier: data]], options: [:])
        #else
        let board = NSPasteboard.general
        board.clearContents()
        let type = NSPasteboard.PasteboardType(kind.type.identifier)
        board.setData(data, forType: type)
        if kind == .png, !inkOnly, let image = NSImage(data: data), let tiff = image.tiffRepresentation {
            board.setData(tiff, forType: .tiff)
        }
        #endif
    }
}

/// CRC-32 (IEEE), for the PNG chunk.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
