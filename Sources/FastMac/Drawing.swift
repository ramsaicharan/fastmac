import AppKit
import SwiftUI

/// Draws a view into a PNG, off screen, and says whether anything readable was drawn.
@MainActor
enum Drawing {
    static func render<V: View>(name: String, content: V, dark: Bool, directory: URL,
                                        width: CGFloat = 420, height: CGFloat = 640, scale: CGFloat = 1) -> [String] {
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else {
            return ["FAIL \(name): appearance unavailable"]
        }
        var lines: [String] = []
        // In addition to SwiftUI's colorScheme, make the matching AppKit
        // appearance current while NSColor and symbol colors resolve.
        appearance.performAsCurrentDrawingAppearance {
            // This outer canvas is a renderer fixture, not an AppKit window.
            // A dynamic NSColor can resolve before SwiftUI installs colorScheme
            // here, producing a light canvas behind dark-mode white text.
            let canvas = dark ? Color(red: 0.12, green: 0.12, blue: 0.13) : Color.white
            let renderer = ImageRenderer(content: content
                .frame(width: width, height: height, alignment: .topLeading)
                .background(canvas)
                .environment(\.colorScheme, dark ? .dark : .light)
                .preferredColorScheme(dark ? .dark : .light))
            renderer.proposedSize = ProposedViewSize(width: width, height: height)
            renderer.scale = scale
            renderer.isOpaque = true
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                lines.append("FAIL \(name): renderer produced no PNG"); return
            }
            let expectedSize = image.width == Int(width * scale) && image.height == Int(height * scale)
            lines.append("\(expectedSize ? "PASS" : "FAIL") \(name) dimensions: \(image.width)×\(image.height)")
            let pixels = contentPixels(image, dark: dark)
            let totalPixels = image.width * image.height
            // Foreground must be present but must not occupy the background.
            // The upper bound catches a white dark-mode canvas that previously
            // looked like almost a full image of valid white foreground.
            let foregroundIsPlausible = pixels >= 200 && pixels < totalPixels / 3
            let percentage = totalPixels > 0 ? Double(pixels) / Double(totalPixels) * 100 : 0
            lines.append("\(foregroundIsPlausible ? "PASS" : "FAIL") \(name) visible foreground: "
                + "\(pixels)/\(totalPixels) pixels (\(String(format: "%.2f", percentage))%)")
            let file = directory.appendingPathComponent(name + ".png")
            do {
                try png.write(to: file, options: .atomic)
                guard let roundTrip = NSBitmapImageRep(data: try Data(contentsOf: file)),
                      roundTrip.pixelsWide == Int(width * scale), roundTrip.pixelsHigh == Int(height * scale) else {
                    lines.append("FAIL \(name): saved PNG dimensions differ"); return
                }
                lines.append("PASS \(name) saved: \(file.path)")
            } catch { lines.append("FAIL \(name): \(error.localizedDescription)") }
        }
        return lines
    }

    /// Normalize the CGImage into known RGBA bytes rather than assuming an
    /// NSBitmapImageRep channel order. A flat background must not pass the check.
    private static func contentPixels(_ image: CGImage, dark: Bool) -> Int {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return 0 }
        let rowBytes = width * 4
        var data = [UInt8](repeating: 0, count: rowBytes * height)
        return data.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return 0 }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let base = storage.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            var count = 0
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = base + y * rowBytes + x * 4
                    let brightness = (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / 765
                    if (dark && brightness > 0.70) || (!dark && brightness < 0.30) { count += 1 }
                }
            }
            return count
        }
    }
}
