import SwiftUI

/// The open folder as tiles, each as large as its share. Click opens one; Command-click ticks it.
struct TreemapView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        GeometryReader { geo in
            let kids = store.current?.children ?? []
            let tiles = Layout.treemap(kids, in: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for t in tiles where t.rect.width > 1.2 && t.rect.height > 1.2 {
                        let r = t.rect.insetBy(dx: 1, dy: 1)
                        let picked = store.isPicked(t.node.path)
                        ctx.fill(Path(roundedRect: r, cornerRadius: 3),
                                 with: .color(Layout.color(t.node.name, depth: 1)))
                        if picked {
                            ctx.stroke(Path(roundedRect: r, cornerRadius: 3),
                                       with: .color(.white), lineWidth: 2.5)
                        }
                        if r.width > 58 && r.height > 24 {
                            let ink: Color = Layout.isLight(depth: 1) ? .black : .white
                            ctx.draw(Text(t.node.name).font(.system(size: 11, weight: .medium))
                                        .foregroundColor(ink),
                                     at: CGPoint(x: r.minX + 7, y: r.minY + 12), anchor: .topLeading)
                            if r.height > 40 {
                                ctx.draw(Text(fmt(t.node.size)).font(.system(size: 10))
                                            .foregroundColor(ink.opacity(0.75)),
                                         at: CGPoint(x: r.minX + 7, y: r.minY + 27), anchor: .topLeading)
                            }
                        }
                    }
                }
                ForEach(tiles.indices, id: \.self) { i in
                    let t = tiles[i]
                    if t.rect.width > 3 && t.rect.height > 3 {
                        HitBox(node: t.node, rect: t.rect,
                               label: "\(t.node.name), \(fmt(t.node.size))")
                    }
                }
            }
        }
        .padding(DS.Space.sm)
    }
}

/// Transparent click/hover target laid over a Canvas-drawn shape.
struct HitBox: View {
    let node: FSNode
    let rect: CGRect
    let label: String
    @EnvironmentObject var store: AppStore

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .help(label)
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.command)
                    || NSEvent.modifierFlags.contains(.shift) {
                    store.togglePick(node)
                } else if !node.children.isEmpty {
                    store.open(node)
                } else {
                    store.togglePick(node)      // nothing inside to show, so a click picks it
                }
            }
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                Button(store.isPicked(node.path) ? "Deselect" : "Select") { store.togglePick(node) }
                Button("Delete…") { store.askToDelete([node.path]) }
            }
    }
}
