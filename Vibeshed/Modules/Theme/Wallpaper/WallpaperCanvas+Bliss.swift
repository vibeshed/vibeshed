import CoreGraphics
import Foundation

/// Bliss: Windows XP's sunlit hill under a blue sky, drawn the way macOS Big Sur drew its
/// hills, as sharp, flowing edges that dissolve into soft gradients. After Basic Apple Guy's
/// macOS Bliss (2021), itself after Charles O'Rear's 1996 photograph.
///
/// The scene is laid out in fractions: `x` across, `y` down. On a display narrower than
/// 3:2 it keeps 3:2 proportions, and the display shows a window onto it around the crest and
/// the flank, as the rendition's iPad and iPhone versions do; wider ones stretch it. The sky
/// is one smooth field. The deep corner, the haze over the horizon and the three hills are
/// clipped to crisp curves, and each is shaded by how far it lies from those curves. Fields
/// are sampled a few hundred times across and smoothed as they're scaled up.
extension WallpaperCanvas {
    mutating func paintBliss() {
        let aspect = Double(width / height), shown = min(1, aspect / 1.5)
        let window = CGRect(x: 0.5 - 0.12 * (1 - shown) - shown / 2, y: 0, width: shown, height: 1)
        let scene = BlissScene(aspect: aspect / shown, using: &rng)
        let tones = isDark
            ? BlissTones.night(sky: daySky, base: base)
            : BlissTones.day(sky: daySky, grass: palette["grass"] ?? palette.green)
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: width / shown, y: -height)
        context.translateBy(x: -window.minX, y: 0)
        let layers: [(CGRect, CGPath?, (Double, Double) -> ThemeColor)] = [
            (CGRect(x: 0, y: 0, width: 1, height: 1), nil, { scene.sky($0, $1, tones) }),
            (CGRect(x: 0.55, y: 0.4, width: 0.45, height: 0.5), scene.haze.region(below: true), {
                scene.horizonHaze($0, $1, tones)
            }),
            (CGRect(x: 0, y: 0, width: 0.32, height: 0.36), scene.deep.region(below: false), {
                scene.deepCorner($0, $1, tones)
            }),
            (CGRect(x: 0.25, y: 0.5, width: 0.75, height: 0.5), scene.horizon.region(below: true), {
                scene.farHill($0, $1, tones)
            }),
            (CGRect(x: 0, y: 0.42, width: 0.9, height: 0.58), scene.hill.region(below: true), {
                scene.nearHill($0, $1, tones)
            }),
            (CGRect(x: 0, y: 0.75, width: 0.45, height: 0.25), scene.meadow.region(below: true), {
                scene.foreground($0, $1, tones)
            }),
        ]
        for (box, clip, color) in layers {
            let visible = box.intersection(window)
            if !visible.isNull, !visible.isEmpty {
                paintField(visible, across: 1 / shown, clip: clip, color: color)
            }
        }
    }

    /// Paints `color` over `box` (in scene space, where the canvas is `across` wide), inside
    /// `clip`. It's sampled a few hundred times across the canvas and the samples are
    /// smoothed as they're scaled up, so only the clip's edge is sharp.
    private func paintField(_ box: CGRect, across: Double, clip: CGPath?, color: (Double, Double) -> ThemeColor) {
        let samples = Double(min(384, max(32, context.width / 3))) * across
        let columns = max(2, Int((samples * box.width).rounded(.up)))
        let rows = max(2, Int((samples * box.height * height / (width * across)).rounded(.up)))
        var pixels = [UInt8](repeating: 255, count: columns * rows * 4)
        for row in 0 ..< rows {
            // An image's first row lands at the box's maxY, which y-down space shows lowest.
            let y = box.maxY - (Double(row) + 0.5) / Double(rows) * box.height
            for column in 0 ..< columns {
                let sample = color(box.minX + (Double(column) + 0.5) / Double(columns) * box.width, y)
                let offset = (row * columns + column) * 4
                pixels[offset] = UInt8(sample.red8)
                pixels[offset + 1] = UInt8(sample.green8)
                pixels[offset + 2] = UInt8(sample.blue8)
            }
        }
        guard let image = bitmapImage(columns: columns, rows: rows, pixels: pixels) else { return }
        context.saveGState()
        if let clip {
            context.addPath(clip)
            context.clip()
        }
        context.draw(image, in: box)
        context.restoreGState()
    }
}

/// Where Bliss's edges run, as curves `y(x)`, nudged by the seed: the hill rises or sinks a
/// little and leans left or right, the deep corner grows or shrinks, the bands drift.
private struct BlissScene {
    /// Width over height, so distances square to a curve come out in canvas heights.
    let aspect: Double
    /// The deep blue sweep in the top-left corner (painted above the curve).
    let deep: BlissCurve
    /// Where the open sky gives way to the pale band and, on the right, the grey cloud.
    let pale: BlissCurve
    /// The bright haze under the cloud on the right.
    let haze: BlissCurve
    /// The far hill's horizon, hazy toward the right.
    let horizon: BlissCurve
    /// The near hill: its crest on the left, then the flank falling away to the bottom.
    let hill: BlissCurve
    /// The pale slope in the bottom-left corner.
    let meadow: BlissCurve

    init(aspect: Double, using rng: inout SeededGenerator) {
        self.aspect = aspect
        let rise = rng.between(-0.025, 0.025), lean = rng.between(-0.03, 0.03)
        let corner = rng.between(0.9, 1.12), band = rng.between(-0.015, 0.015), drift = rng.between(-0.03, 0.03)
        func curve(_ points: [(Double, Double)], shift: (Double, Double) -> (Double, Double)) -> BlissCurve {
            BlissCurve(points.map { point in
                let (dx, dy) = shift(point.0, point.1)
                return CGPoint(x: point.0 + dx, y: point.1 + dy + rng.between(-0.004, 0.004))
            })
        }
        deep = curve([
            (-0.05, 0.3), (0, 0.27), (0.05, 0.236), (0.1, 0.188), (0.145, 0.135), (0.175, 0.085), (0.197, 0.04),
            (0.215, 0), (0.235, -0.05),
        ]) { x, y in (x * (corner - 1), y * (corner - 1)) }
        pale = curve([
            (-0.05, 0.4), (0, 0.392), (0.12, 0.388), (0.25, 0.36), (0.4, 0.345), (0.5, 0.335), (0.57, 0.325),
            (0.61, 0.31), (0.65, 0.285), (0.68, 0.24), (0.7, 0.17), (0.72, 0.1), (0.75, 0.05), (0.785, 0),
            (0.83, -0.06),
        ]) { x, _ in (drift * smoothstep(0.55, 0.7, x), band) }
        haze = curve([
            (0.5, 0.71), (0.62, 0.672), (0.72, 0.64), (0.84, 0.594), (0.93, 0.556), (1, 0.522), (1.05, 0.497),
        ]) { _, _ in (0, band * 1.3) }
        horizon = curve([
            (0.2, 0.56), (0.3, 0.562), (0.36, 0.575), (0.44, 0.632), (0.53, 0.694), (0.655, 0.75), (0.78, 0.782),
            (0.9, 0.795), (1, 0.8), (1.05, 0.8),
        ]) { _, _ in (lean * 0.5, rise) }
        hill = curve([
            (-0.05, 0.52), (0, 0.505), (0.06, 0.49), (0.12, 0.486), (0.2, 0.5), (0.27, 0.535), (0.33, 0.585),
            (0.375, 0.635), (0.44, 0.69), (0.5, 0.75), (0.545, 0.806), (0.59, 0.861), (0.635, 0.917), (0.68, 0.972),
            (0.72, 1.03), (0.75, 1.08),
        ]) { _, _ in (lean, rise) }
        meadow = curve([
            (-0.05, 0.815), (0, 0.83), (0.08, 0.86), (0.16, 0.915), (0.25, 0.97), (0.32, 1.02), (0.36, 1.06),
        ]) { _, _ in (0, rise * 0.6) }
    }

    /// The open sky, misty under the deep corner, over the pale band and the grey cloud.
    func sky(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        let below = pale.depth(x, y, aspect: aspect)
        // Crisp along the band and at the top, soft down the middle of the cloud's edge.
        let softness = 0.012 + 0.09 * smoothstep(0.55, 0.62, x) * smoothstep(0, 0.12, y) * (1 - smoothstep(0.2, 0.3, y))
        var band = tones.band.mix(tones.haze, smoothstep(0.36, 0.75, y))
        band = tones.bandLeft.mix(band, smoothstep(0, 0.45, x))
        band = band.mix(tones.cloud, 0.35 * (1 - smoothstep(0, 0.08, below)) * smoothstep(0.15, 0.3, x))
        // The cloud is bluer near its upper edge, fading to grey toward the right.
        let cloud = tones.cloud.mix(tones.cloudLow, smoothstep(0, 0.5, y))
            .mix(tones.sky, 0.32 * (1 - smoothstep(0, 0.25, below)) * (1 - smoothstep(0.25, 0.36, y)))
        let cloudiness = max(smoothstep(0.45, 1, x) * (1 - smoothstep(0.45, 0.68, y)), 1 - smoothstep(0.25, 0.36, y))
        let across = (x + 0.05) * aspect, down = (y - 0.36) * 1.3
        let mist = (1 - smoothstep(0, 1.05, (across * across + down * down).squareRoot())) * smoothstep(0.06, 0.2, y)
        var open = tones.sky.mix(tones.mist, 0.95 * mist)
        // Deepening toward the corner's upper edge, which melts into the sky.
        let corner = deep.depth(x, y, aspect: aspect)
        open = open.mix(tones.deep, 0.4 * (1 - smoothstep(0, 0.05, corner)) * (1 - smoothstep(0.06, 0.16, y)))
        return open.mix(band.mix(cloud, cloudiness), smoothstep(-softness, softness, below))
    }

    /// The deep corner: sharp along its lower edge, melting into the sky along its upper one.
    func deepCorner(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        let inside = -deep.depth(x, y, aspect: aspect)
        let melt = 1 - smoothstep(0.06, 0.16, y)
        var color = tones.deep.mix(tones.deepLow, 0.6 * smoothstep(0.1, 0.3, y))
        color = color.mix(tones.sky, 0.2 * (1 - smoothstep(0, 0.03, inside)) * (1 - melt))
        return color.mix(sky(x, y, tones), melt * (1 - smoothstep(0, 0.05, inside)))
    }

    /// The sky brightening under the cloud's edge, which only shows on the right.
    func horizonHaze(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        sky(x, y, tones).mix(tones.haze, 0.9 * smoothstep(0.62, 0.97, x))
    }

    /// The far hill: in the near hill's shadow along its flank and at the bottom, hazy along
    /// the horizon, more so to the right.
    func farHill(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        var color = tones.grass.mix(tones.grassDark, 0.5 * smoothstep(0.9, 1, y))
        let behind = -hill.depth(x, y, aspect: aspect), reach = 0.04 + 0.22 * smoothstep(0.75, 1, y)
        let shadow = 0.9 * smoothstep(0.7, 0.84, y) * (1 - smoothstep(reach * 0.3, reach, behind))
        color = color.mix(tones.grassDark, shadow)
        // Hazier to the right, and where it first shows from behind the near hill.
        let right = smoothstep(0.4, 0.97, x), under = horizon.depth(x, y, aspect: aspect)
        let haze = 0.3 + 0.6 * right + 0.4 * (1 - smoothstep(0.33, 0.46, x))
        return color.mix(tones.grassHaze, haze * (1 - smoothstep(0, 0.03 + 0.1 * right, under)))
    }

    /// The near hill: lit on its crest, darkening toward the flank's edge, more so lower down.
    func nearHill(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        let inside = hill.depth(x, y, aspect: aspect)
        // Only where it falls away to the right.
        let flank = smoothstep(0.08, 0.4, hill.slope(x) / aspect)
        let reach = 0.1 + 0.14 * smoothstep(0.6, 1, y)
        let shade = (1 - smoothstep(0.02, reach, inside)) * (0.38 + 0.62 * smoothstep(0.55, 0.9, y)) * flank
        let crest = 0.08 * (1 - smoothstep(0, 0.03, inside)) * (1 - flank)
        return tones.grass.mix(tones.grassDark, shade).mix(tones.grassHaze, crest)
    }

    /// The pale slope in front, lightest in the corner.
    func foreground(_ x: Double, _ y: Double, _ tones: BlissTones) -> ThemeColor {
        let inside = meadow.depth(x, y, aspect: aspect)
        let light = 0.7 * smoothstep(0, 0.14, inside) + 0.6 * (1 - smoothstep(0, 0.35, x))
        return tones.grassPaleEdge.mix(tones.grassPale, light)
    }
}

/// A smooth function through control points (ascending `x`): cubic Hermite with Catmull-Rom
/// tangents, straight beyond the ends. Tabulated, so a lookup costs next to nothing.
private struct BlissCurve {
    private static let start = -0.2, step = 0.001, count = 1401
    private let table: [Double]

    init(_ points: [CGPoint]) {
        let xs = points.map { Double($0.x) }, ys = points.map { Double($0.y) }
        let last = points.count - 1
        let tangents = (0 ... last).map { index in
            let before = max(index - 1, 0), after = min(index + 1, last)
            return (ys[after] - ys[before]) / (xs[after] - xs[before])
        }
        table = (0 ..< Self.count).map { entry in
            let x = Self.start + Double(entry) * Self.step
            if x <= xs[0] { return ys[0] + tangents[0] * (x - xs[0]) }
            if x >= xs[last] { return ys[last] + tangents[last] * (x - xs[last]) }
            let index = (xs.lastIndex { $0 <= x } ?? 0)
            let span = xs[index + 1] - xs[index], along = (x - xs[index]) / span
            let squared = along * along, cubed = squared * along
            return (2 * cubed - 3 * squared + 1) * ys[index] + (cubed - 2 * squared + along) * span * tangents[index]
                + (3 * squared - 2 * cubed) * ys[index + 1] + (cubed - squared) * span * tangents[index + 1]
        }
    }

    func callAsFunction(_ x: Double) -> Double {
        let position = min(max((x - Self.start) / Self.step, 0), Double(Self.count - 1))
        let index = min(Int(position), Self.count - 2)
        return table[index] + (table[index + 1] - table[index]) * (position - Double(index))
    }

    func slope(_ x: Double) -> Double {
        (self(x + 0.002) - self(x - 0.002)) / 0.004
    }

    /// How far `(x, y)` lies below the curve (negative above it), measured square to the
    /// curve, in canvas heights.
    func depth(_ x: Double, _ y: Double, aspect: Double) -> Double {
        let slope = self.slope(x) / aspect
        return (y - self(x)) / (1 + slope * slope).squareRoot()
    }

    /// The canvas below the curve, or above it, in scene space.
    func region(below: Bool) -> CGPath {
        let path = CGMutablePath()
        let edge = below ? 1.1 : -0.1
        path.addLines(between: stride(from: -0.05, through: 1.05, by: 0.0025).map {
            CGPoint(x: $0, y: min(max(self($0), -0.1), 1.1))
        })
        path.addLine(to: CGPoint(x: 1.05, y: edge))
        path.addLine(to: CGPoint(x: -0.05, y: edge))
        path.closeSubpath()
        return path
    }
}

/// Bliss's colors: the sky's family from the theme's sky, the hill's from its grass (or
/// green), in the proportions of the macOS rendition, whose sky is #62B4E0 and hill #8BBD00.
private struct BlissTones {
    let deep, deepLow, sky, mist, bandLeft, band, cloud, cloudLow, haze: ThemeColor
    let grass, grassDark, grassPale, grassPaleEdge, grassHaze: ThemeColor

    static func day(sky: ThemeColor, grass: ThemeColor) -> BlissTones {
        let (hue, saturation, _) = sky.hsl
        func tone(_ shift: Double, _ ratio: Double, _ lightness: Double) -> ThemeColor {
            ThemeColor(hue: hue + shift, saturation: min(1, saturation * ratio), lightness: lightness)
        }
        let (green, vivid, light) = grass.hsl
        func turf(_ shift: Double, _ ratio: Double, _ lightness: Double) -> ThemeColor {
            ThemeColor(hue: green + shift, saturation: min(1, vivid * ratio), lightness: min(0.92, lightness))
        }
        let haze = tone(3, 1.31, 0.931)
        return BlissTones(
            deep: tone(-3, 1.47, 0.427), deepLow: tone(0, 1, 0.46), sky: sky, mist: tone(-10, 0.56, 0.71),
            bandLeft: tone(-15, 0.62, 0.873), band: tone(0, 0.8, 0.853), cloud: tone(2, 0.59, 0.765),
            cloudLow: tone(2, 0.65, 0.8), haze: haze,
            grass: grass, grassDark: turf(7, 1, light * 0.74), grassPale: turf(-3, 0.6, light + 0.255),
            grassPaleEdge: turf(0, 0.6, light + 0.135), grassHaze: haze.mix(grass, 0.12)
        )
    }

    /// Night, after the rendition's dark variant: the sky's hue in navy, the hills
    /// silhouettes, the band over the horizon still glowing, all leaning toward the theme's
    /// own background.
    static func night(sky: ThemeColor, base: ThemeColor) -> BlissTones {
        let (hue, saturation, _) = sky.hsl
        let chroma = min(0.55, saturation * 0.8)
        func tone(_ shift: Double, _ lightness: Double) -> ThemeColor {
            ThemeColor(hue: hue + shift, saturation: chroma, lightness: lightness).mix(base, 0.25)
        }
        let haze = tone(-1, 0.3), hill = tone(7, 0.12)
        return BlissTones(
            deep: tone(8, 0.085), deepLow: tone(5, 0.1), sky: tone(6, 0.11), mist: tone(0, 0.16),
            bandLeft: tone(-3, 0.4), band: tone(0, 0.33), cloud: tone(4, 0.15), cloudLow: tone(2, 0.2), haze: haze,
            grass: hill, grassDark: tone(9, 0.075), grassPale: tone(0, 0.24), grassPaleEdge: tone(2, 0.19),
            grassHaze: haze.mix(hill, 0.3)
        )
    }
}
