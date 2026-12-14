import AppKit
import Combine
import ImageIO

final class IslandArtwork: ObservableObject {
    private static let placeholder = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)!
    @Published private(set) var image = placeholder
    @Published private(set) var title = ""
    private var request: Task<Void, Never>?
    private let cache: NSCache<NSData, Images> = {
        let cache = NSCache<NSData, Images>()
        cache.countLimit = 16
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private final class Images: Sendable {
        let large: CGImage
        let small: CGImage

        init(_ image: CGImage) {
            large = image
            let side = min(image.width, image.height)
            let square = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
            guard let context = IslandArtwork.context(side: 64) else { small = image; return }
            context.interpolationQuality = .high
            context.draw(image.cropping(to: square) ?? image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            small = context.makeImage() ?? image
        }
    }

    @MainActor
    func load(data: Data?, title: String, icon: @escaping () -> NSImage?,
              publish: @escaping (NSImage, Bool) -> Void) {
        request?.cancel()
        self.title = title
        image = Self.placeholder
        request = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            var images: Images?
            if let data {
                images = cache.object(forKey: data as NSData)
                if images == nil {
                    images = await Self.decode(data)
                    guard !Task.isCancelled else { return }
                    if let images {
                        cache.setObject(images, forKey: data as NSData, cost: data.count + 256 * 256 * 4 + 64 * 64 * 4)
                    }
                }
            }
            let fallback = images == nil
            if fallback, let source = icon()?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                images = await Self.trimIcon(source)
            }
            guard !Task.isCancelled else { return }
            image = images.map { NSImage(cgImage: $0.small, size: .zero) } ?? Self.placeholder
            publish(images.map { NSImage(cgImage: $0.large, size: .zero) } ?? Self.placeholder, fallback)
        }
    }

    private static func decode(_ data: Data) async -> Images? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 256]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Images(image)
    }

    private static func context(side: Int) -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func trimIcon(_ image: CGImage) async -> Images? {
        let side = 256
        guard let bitmap = context(side: side), let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var inset = side / 2
        for row in 0..<side {
            for column in 0..<side where bytes[(row * side + column) * 4 + 3] > 0 {
                inset = min(inset, row, column, side - 1 - row, side - 1 - column)
            }
        }
        guard inset < side / 2, let icon = bitmap.makeImage() else { return nil }
        let bounds = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        return Images(icon.cropping(to: bounds) ?? icon)
    }
}
