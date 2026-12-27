import Foundation

enum LayoutSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool) { lines.append("\(ok ? "PASS" : "FAIL")  \(label)") }
        func nodes(_ sizes: [Int64]) -> [FSNode] {
            sizes.enumerated().map { index, size in
                let node = FSNode(name: "Folder \(index)", path: "/fixture/\(index)", isDir: true)
                node.size = size
                return node
            }
        }
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 500), area = 800.0 * 500
        let sizes: [Int64] = [600, 300, 200, 100, 50, 50, 10, 1]
        let tiles = Layout.treemap(nodes(sizes), in: bounds), total = Double(sizes.reduce(0, +))
        check("every folder gets a tile", tiles.count == sizes.count)
        check("a tile is as large as its folder's share", zip(tiles, sizes).allSatisfy { tile, size in
            abs(Double(tile.rect.width * tile.rect.height) - Double(size) / total * area) < 0.5
        })
        check("tiles stay inside the map", tiles.allSatisfy { bounds.insetBy(dx: -0.01, dy: -0.01).contains($0.rect) })
        check("tiles never overlap", tiles.indices.allSatisfy { i in
            tiles.indices.allSatisfy { j in
                guard i < j else { return true }
                let shared = tiles[i].rect.intersection(tiles[j].rect)
                return shared.isNull || shared.width * shared.height < 0.01
            }
        })
        check("folders of one size each get their own tile", Set(Layout.treemap(nodes([7, 7, 7, 7]), in: bounds).map(\.node.path)).count == 4)
        check("empty folders take no room", Layout.treemap(nodes([5, 0, 0]), in: bounds).count == 1)
        check("nothing to draw gives nothing", Layout.treemap([], in: bounds).isEmpty && Layout.treemap(nodes([5]), in: .zero).isEmpty)
        let started = Date()
        let wide = Layout.treemap(nodes((1...5_000).reversed().map(Int64.init)), in: bounds)
        check("a folder with 5,000 folders is laid out in well under a second", !wide.isEmpty && Date().timeIntervalSince(started) < 1)
        return lines
    }
}
