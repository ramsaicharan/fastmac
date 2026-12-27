import SwiftUI

/// Pure geometry. Kept apart from the views so each algorithm can be reasoned about alone.
enum Layout {

    // MARK: squarified treemap

    struct Tile { let node: FSNode; let rect: CGRect }

    static func treemap(_ kids: [FSNode], in bounds: CGRect) -> [Tile] {
        let live = kids.filter { $0.size > 0 }
        let total = live.reduce(Int64(0)) { $0 + $1.size }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return [] }

        var out: [Tile] = []
        // Work in Double throughout. CGFloat and Double are the same type on 64-bit, but
        // only the Xcode toolchain bridges them implicitly here — Command Line Tools'
        // Swift rejects [CGFloat] where [Double] is expected, so be explicit.
        let boundsW = Double(bounds.width), boundsH = Double(bounds.height)
        let items = live.map { (node: $0,
                                area: Double($0.size) / Double(total) * boundsW * boundsH) }
        var x = Double(bounds.minX), y = Double(bounds.minY), w = boundsW, h = boundsH
        var i = 0

        func worst(_ row: [Double], _ sum: Double, _ side: Double) -> Double {
            guard sum > 0, side > 0 else { return 0 }
            let thickness = sum / side
            var lo = Double.infinity, hi = 0.0
            for a in row { let len = a / thickness; lo = min(lo, len); hi = max(hi, len) }
            guard hi > 0, thickness > 0 else { return 0 }
            return min(thickness / hi, lo / thickness)   // 1.0 is a perfect square
        }

        while i < items.count {
            let horizontal = w >= h
            let side = horizontal ? h : w
            guard side > 0 else { break }

            // Track the row by index range, not by value: two folders of identical size
            // would otherwise resolve to the same node.
            let start = i
            var areas = [items[i].area]
            var sum = items[i].area
            var best = worst(areas, sum, side)
            i += 1
            while i < items.count {
                let next = sum + items[i].area
                let score = worst(areas + [items[i].area], next, side)
                if score < best { break }          // adding it makes the row worse — close it
                areas.append(items[i].area); sum = next; best = score; i += 1
            }

            let thickness = sum / side
            var offset = horizontal ? y : x
            for idx in start..<i {
                let len = items[idx].area / thickness
                let r = horizontal
                    ? CGRect(x: x, y: offset, width: thickness, height: len)
                    : CGRect(x: offset, y: y, width: len, height: thickness)
                // CGRect takes CGFloat; the values above are Double by design.
                out.append(Tile(node: items[idx].node, rect: r))
                offset += len
            }
            if horizontal { x += thickness; w -= thickness } else { y += thickness; h -= thickness }
            if w <= 0.5 || h <= 0.5 { break }
        }
        return out
    }

    /// Stable hue per name so a folder keeps its colour between views and rescans.
    static func color(_ name: String, depth: Int) -> Color {
        var h = 0
        for b in name.utf8 { h = (h &* 31 &+ Int(b)) & 0xFFFFFF }
        let hue = Double(abs(h) % 360) / 360
        let light = max(0.26, 0.60 - Double(depth) * 0.06)
        return Color(hue: hue, saturation: 0.52, brightness: light + 0.18)
    }
    static func isLight(depth: Int) -> Bool { (0.60 - Double(depth) * 0.06) > 0.52 }
}
