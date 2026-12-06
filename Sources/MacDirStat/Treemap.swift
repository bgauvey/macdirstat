import Foundation
import CoreGraphics

/// Rectangle stored as edges so adjacent tiles share bit-identical boundaries (gapless pixel tiling).
struct TRect {
    var x0: Double, y0: Double, x1: Double, y1: Double
    var width: Double { x1 - x0 }
    var height: Double { y1 - y0 }
    func contains(_ x: Double, _ y: Double) -> Bool { x >= x0 && x < x1 && y >= y0 && y < y1 }
    var cgRect: CGRect { CGRect(x: x0, y: y0, width: width, height: height) }
}

struct RGB {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
}

enum Palette {
    /// Colors for the largest extensions (by total size), in rank order. Same spirit as WinDirStat.
    static let ranked: [RGB] = [
        RGB(0.20, 0.35, 1.00), RGB(1.00, 0.15, 0.15), RGB(0.15, 0.85, 0.15), RGB(0.10, 0.90, 0.90),
        RGB(0.95, 0.20, 0.95), RGB(1.00, 0.90, 0.10), RGB(0.55, 0.55, 1.00), RGB(1.00, 0.60, 0.15),
        RGB(0.55, 1.00, 0.55), RGB(1.00, 0.55, 0.60), RGB(0.60, 0.25, 1.00), RGB(0.10, 0.60, 0.65),
        RGB(0.75, 0.75, 0.20), RGB(1.00, 0.40, 0.70), RGB(0.30, 0.70, 1.00), RGB(0.70, 0.45, 0.25),
    ]
    static let noExtension = RGB(0.78, 0.78, 0.78)
    static let directoryLeaf = RGB(0.45, 0.45, 0.45)
    static let dimmed = RGB(0.22, 0.22, 0.24)

    /// Stable muted color for extensions outside the top ranks.
    static func hashed(_ s: String) -> RGB {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let hue = Double(h % 360) / 360.0
        return hsb(hue, 0.35, 0.80)
    }

    static func hsb(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        let i = Int(h * 6) % 6
        let f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return RGB(v, t, p)
        case 1: return RGB(q, v, p)
        case 2: return RGB(p, v, t)
        case 3: return RGB(p, q, v)
        case 4: return RGB(t, p, v)
        default: return RGB(v, p, q)
        }
    }
}

/// Squarified treemap layout (Bruls, Huizing, van Wijk).
enum TreemapLayout {
    /// Calls `visit` for each child of `node` with positive size, with its rectangle inside `rect`.
    /// Requires children sorted by size descending.
    static func layout(_ node: FileNode, in rect: TRect, _ visit: (FileNode, TRect) -> Void) {
        let kids = node.children
        var n = kids.count
        while n > 0 && kids[n - 1].size <= 0 { n -= 1 }
        guard n > 0, rect.width > 0, rect.height > 0 else { return }

        var remainingTotal = 0.0
        for i in 0..<n { remainingTotal += Double(kids[i].size) }

        var x0 = rect.x0, y0 = rect.y0
        let x1 = rect.x1, y1 = rect.y1
        var i = 0
        while i < n && remainingTotal > 0 {
            let w = x1 - x0, h = y1 - y0
            if w <= 0 || h <= 0 { return }
            // Rows are laid along the shorter side.
            let horizontalRow = w < h
            let side = horizontalRow ? w : h
            let scale = (w * h) / remainingTotal
            let side2 = side * side
            let maxA = Double(kids[i].size) * scale

            var rowSum = 0.0
            var j = i
            var worst = Double.infinity
            while j < n {
                let s = Double(kids[j].size)
                let ns = rowSum + s
                let sumA = ns * scale
                let minA = s * scale
                let ratio = max(side2 * maxA / (sumA * sumA), (sumA * sumA) / (side2 * minA))
                if j > i && ratio > worst { break }
                worst = ratio
                rowSum = ns
                j += 1
            }

            let isLast = j >= n
            let thickness = rowSum * scale / side
            if horizontalRow {
                let rowEnd = isLast ? y1 : min(y1, y0 + thickness)
                var pos = x0
                for k in i..<j {
                    let next = (k == j - 1) ? x1 : pos + Double(kids[k].size) / rowSum * side
                    visit(kids[k], TRect(x0: pos, y0: y0, x1: next, y1: rowEnd))
                    pos = next
                }
                y0 = rowEnd
            } else {
                let rowEnd = isLast ? x1 : min(x1, x0 + thickness)
                var pos = y0
                for k in i..<j {
                    let next = (k == j - 1) ? y1 : pos + Double(kids[k].size) / rowSum * side
                    visit(kids[k], TRect(x0: x0, y0: pos, x1: rowEnd, y1: next))
                    pos = next
                }
                x0 = rowEnd
            }
            remainingTotal -= rowSum
            i = j
        }
    }

    static func hitTest(root: FileNode, bounds: TRect, x: Double, y: Double) -> FileNode? {
        guard bounds.contains(x, y) else { return nil }
        var node = root
        var r = bounds
        while node.isDirectory && !node.children.isEmpty {
            var found: (FileNode, TRect)?
            layout(node, in: r) { c, cr in
                if found == nil && cr.contains(x, y) { found = (c, cr) }
            }
            guard let f = found else { break }
            node = f.0
            r = f.1
        }
        return node
    }

    static func rect(of target: FileNode, root: FileNode, bounds: TRect) -> TRect? {
        var chain: [FileNode] = []
        var n: FileNode? = target
        while let x = n, x !== root { chain.append(x); n = x.parent }
        guard n != nil else { return nil }
        var r = bounds
        var parent = root
        for child in chain.reversed() {
            var found: TRect?
            layout(parent, in: r) { c, cr in if c === child { found = cr } }
            guard let f = found else { return nil }
            r = f
            parent = child
        }
        return r
    }
}

/// Cushion treemap renderer (van Wijk & van de Wetering), like WinDirStat.
final class TreemapRenderer {
    private struct Surface { var x2 = 0.0, y2 = 0.0, x1 = 0.0, y1 = 0.0 }

    private static let ambient = 0.15
    private static let initialHeight = 0.38
    private static let scaleFactor = 0.91
    private static let light: (Double, Double, Double) = {
        let (x, y, z) = (-1.0, -1.0, 10.0)
        let len = (x * x + y * y + z * z).squareRoot()
        return (x / len, y / len, z / len)
    }()

    private let buf: UnsafeMutableBufferPointer<UInt32>
    private let width: Int
    private let height: Int
    private let colors: [RGB]
    private let highlight: UInt16?
    private let isCancelled: () -> Bool
    private var visited = 0
    private(set) var cancelled = false

    private init(buf: UnsafeMutableBufferPointer<UInt32>, width: Int, height: Int,
                 colors: [RGB], highlight: UInt16?, isCancelled: @escaping () -> Bool) {
        self.buf = buf; self.width = width; self.height = height
        self.colors = colors; self.highlight = highlight; self.isCancelled = isCancelled
    }

    static func render(root: FileNode, width: Int, height: Int, colors: [RGB],
                       highlight: UInt16?, isCancelled: @escaping () -> Bool) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt32](repeating: 0xFF1C1C1E, count: width * height)
        var wasCancelled = false
        pixels.withUnsafeMutableBufferPointer { b in
            let r = TreemapRenderer(buf: b, width: width, height: height, colors: colors,
                                    highlight: highlight, isCancelled: isCancelled)
            r.renderNode(root, TRect(x0: 0, y0: 0, x1: Double(width), y1: Double(height)),
                         Surface(), initialHeight)
            wasCancelled = r.cancelled
        }
        if wasCancelled { return nil }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func renderNode(_ node: FileNode, _ r: TRect, _ surface: Surface, _ h: Double) {
        if cancelled { return }
        visited += 1
        if visited & 0xFFF == 0, isCancelled() { cancelled = true; return }

        let px0 = max(0, Int(r.x0.rounded())), px1 = min(width, Int(r.x1.rounded()))
        let py0 = max(0, Int(r.y0.rounded())), py1 = min(height, Int(r.y1.rounded()))
        if px1 <= px0 || py1 <= py0 { return }

        var s = surface
        addRidge(&s, r, h)

        if node.isDirectory, let first = node.children.first, first.size > 0 {
            TreemapLayout.layout(node, in: r) { child, cr in
                self.renderNode(child, cr, s, h * Self.scaleFactor)
            }
        } else {
            paint(px0, px1, py0, py1, s, color(for: node))
        }
    }

    private func color(for node: FileNode) -> RGB {
        if node.isDirectory { return highlight == nil ? Palette.directoryLeaf : Palette.dimmed }
        if let hl = highlight, node.extIndex != hl { return Palette.dimmed }
        let e = Int(node.extIndex)
        if e == 0 { return Palette.noExtension }
        return e < colors.count ? colors[e] : Palette.noExtension
    }

    private func addRidge(_ s: inout Surface, _ r: TRect, _ h: Double) {
        let h4 = 4 * h
        let w = r.width, hh = r.height
        if w > 0 {
            let wf = h4 / w
            s.x1 += wf * (r.x1 + r.x0)
            s.x2 -= wf
        }
        if hh > 0 {
            let hf = h4 / hh
            s.y1 += hf * (r.y1 + r.y0)
            s.y2 -= hf
        }
    }

    private func paint(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int, _ s: Surface, _ c: RGB) {
        let (lx, ly, lz) = Self.light
        let ia = Self.ambient
        let isl = 1 - ia
        let cr = c.r * 255 * 1.2, cg = c.g * 255 * 1.2, cb = c.b * 255 * 1.2
        for iy in y0..<y1 {
            let ny = -(2 * s.y2 * (Double(iy) + 0.5) + s.y1)
            let row = iy * width
            for ix in x0..<x1 {
                let nx = -(2 * s.x2 * (Double(ix) + 0.5) + s.x1)
                var cosa = (nx * lx + ny * ly + lz) / (nx * nx + ny * ny + 1).squareRoot()
                if cosa > 1 { cosa = 1 }
                var p = isl * cosa
                if p < 0 { p = 0 }
                p += ia
                let r = UInt32(min(255, cr * p))
                let g = UInt32(min(255, cg * p))
                let b = UInt32(min(255, cb * p))
                buf[row + ix] = 0xFF00_0000 | (r << 16) | (g << 8) | b
            }
        }
    }
}
