import Foundation
import SwiftUI
import UIKit

/// Colours taken from an album cover for the Now Playing backdrop: a main glow at the top, two
/// softer ones in the bottom corners, and a light tint for accents. A black-and-white cover gives
/// greys, so the backdrop stays neutral.
struct AlbumPalette: Hashable {
    /// Hue 0–1, saturation 0–1, brightness 0–1.
    struct HSB: Hashable {
        var h: Double
        var s: Double
        var b: Double

        var color: Color { Color(hue: h, saturation: s, brightness: b) }
    }

    let primary: HSB
    let secondary: HSB
    let tertiary: HSB
    let isMonochrome: Bool

    static let neutral = AlbumPalette(
        primary: HSB(h: 0.7, s: 0.02, b: 0.55),
        secondary: HSB(h: 0.7, s: 0.02, b: 0.4),
        tertiary: HSB(h: 0.7, s: 0.02, b: 0.35),
        isMonochrome: true
    )

    /// The glows: the cover's hue, brightness evened out so any cover reads on a dark screen.
    var glow1: Color { HSB(h: primary.h, s: min(primary.s, 0.8), b: 0.62).color }
    var glow2: Color { HSB(h: secondary.h, s: min(secondary.s, 0.75), b: 0.5).color }
    var glow3: Color { HSB(h: tertiary.h, s: min(tertiary.s, 0.7), b: 0.48).color }
    /// The dark ground, faintly tinted toward the main colour.
    var base: Color { HSB(h: primary.h, s: isMonochrome ? 0 : 0.35, b: 0.07).color }
    /// Titles on the album backdrop: near-white with a breath of the cover's hue.
    var text: Color { isMonochrome ? Color(white: 0.95) : HSB(h: primary.h, s: min(primary.s, 0.06), b: 0.98).color }
    /// Secondary text (artists, times, hints): a soft tint of the cover's hue, still 4.5:1 on the dark ground.
    var subtext: Color { isMonochrome ? Color(white: 0.68) : HSB(h: primary.h, s: min(primary.s, 0.22), b: 0.80).color }
    /// Text accents (artist name, section labels): a light tint of the main colour.
    var accent: Color { isMonochrome ? Color(white: 0.86) : HSB(h: primary.h, s: min(primary.s, 0.45), b: 1).color }

    static func hsb(r: Double, g: Double, b: Double) -> HSB {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return HSB(h: h, s: mx == 0 ? 0 : d / mx, b: mx)
    }

    /// Picks the cover's colours from its pixels (0–1 RGB, any number). Colourful pixels are grouped
    /// into 12 hue buckets, each weighted by how vivid its pixels are; the strongest bucket is the main
    /// glow, the strongest one clearly apart from it the second, and so on. Fewer than 8% colourful
    /// pixels: a black-and-white cover, greys.
    static func from(pixels: [(Double, Double, Double)]) -> AlbumPalette {
        guard !pixels.isEmpty else { return .neutral }
        var weight = [Double](repeating: 0, count: 12)
        var sumS = [Double](repeating: 0, count: 12)
        var sumX = [Double](repeating: 0, count: 12), sumY = [Double](repeating: 0, count: 12)
        var colourful = 0
        var brightness = 0.0
        for (r, g, b) in pixels {
            let c = hsb(r: r, g: g, b: b)
            brightness += c.b
            guard c.s > 0.22, c.b > 0.18 else { continue }
            colourful += 1
            let i = min(11, Int(c.h * 12))
            let w = c.s * c.b
            weight[i] += w
            sumS[i] += c.s * w
            // Hue is an angle: average it as a direction so reds near 0 and 1 don't cancel out.
            sumX[i] += cos(c.h * 2 * .pi) * w
            sumY[i] += sin(c.h * 2 * .pi) * w
        }
        guard Double(colourful) / Double(pixels.count) >= 0.08 else {
            let avg = brightness / Double(pixels.count)
            let grey = HSB(h: 0.7, s: 0.02, b: 0.35 + avg * 0.35)
            return AlbumPalette(primary: grey, secondary: HSB(h: 0.7, s: 0.02, b: grey.b * 0.75), tertiary: HSB(h: 0.7, s: 0.02, b: grey.b * 0.6), isMonochrome: true)
        }
        func colour(_ i: Int) -> HSB {
            var h = atan2(sumY[i], sumX[i]) / (2 * .pi)
            if h < 0 { h += 1 }
            return HSB(h: h, s: sumS[i] / weight[i], b: 0.6)
        }
        func apart(_ a: Int, _ b: Int) -> Bool { min(abs(a - b), 12 - abs(a - b)) >= 2 }
        let ranked = weight.indices.filter { weight[$0] > 0 }.sorted { weight[$0] > weight[$1] }
        let first = ranked[0]
        let second = ranked.first { apart($0, first) && weight[$0] >= weight[first] * 0.12 }
        let third = ranked.first { i in
            guard i != second, apart(i, first), weight[i] >= weight[first] * 0.08 else { return false }
            if let second { return apart(i, second) }
            return true
        }
        let p = colour(first)
        // A one-colour cover: the other glows are neighbouring shades of it.
        let s = second.map(colour) ?? HSB(h: (p.h + 0.06).truncatingRemainder(dividingBy: 1), s: p.s * 0.8, b: 0.6)
        let t = third.map(colour) ?? HSB(h: (p.h + 0.94).truncatingRemainder(dividingBy: 1), s: p.s * 0.7, b: 0.6)
        return AlbumPalette(primary: p, secondary: s, tertiary: t, isMonochrome: false)
    }
}

/// Downloads a cover, shrinks it to 24×24 and reads its palette. Remembers answers for the session.
actor PaletteLookup {
    static let shared = PaletteLookup()
    private var cache: [URL: AlbumPalette] = [:]

    func palette(for url: URL) async -> AlbumPalette? {
        if let known = cache[url] { return known }
        guard let reply = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: reply.0)?.cgImage else { return nil }
        let side = 24
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { i in
            (Double(bytes[i]) / 255, Double(bytes[i + 1]) / 255, Double(bytes[i + 2]) / 255)
        }
        let palette = AlbumPalette.from(pixels: pixels)
        cache[url] = palette
        return palette
    }
}
