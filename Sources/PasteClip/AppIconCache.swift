import AppKit

/// Source app icons rasterized at the list row size. Cleared when the panel closes
/// so large multi-resolution app icon bundles never stay resident in memory.
final class AppIconCache {
    static let size = CGSize(width: 22, height: 22)

    private let cache = NSCache<NSString, NSImage>()
    private var missing: Set<String> = []

    init() {
        cache.countLimit = 32
    }

    func icon(forBundleID bundleID: String) -> NSImage? {
        let key = bundleID as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard !missing.contains(bundleID) else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missing.insert(bundleID)
            return nil
        }
        let source = NSWorkspace.shared.icon(forFile: url.path)
        let rendered = Self.rasterize(source, size: Self.size)
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    func clear() {
        cache.removeAllObjects()
        missing.removeAll()
    }

    /// Rasterizes to a single 2x bitmap so `NSCache` does not retain full 1024px icon sets.
    private static func rasterize(_ source: NSImage, size: CGSize) -> NSImage {
        let pixelsWide = Int(size.width * 2)
        let pixelsHigh = Int(size.height * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let copy = (source.copy() as? NSImage) ?? source
            copy.size = size
            return copy
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}
