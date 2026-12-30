import CryptoKit
import ImageIO
import UIKit

// Serialize image work so one screen of large attachments has bounded decode concurrency.
actor ChatImages {
    static let shared = ChatImages()
    private let thumbnails = NSCache<NSData, UIImage>()

    private init() {
        thumbnails.countLimit = 48
        thumbnails.totalCostLimit = 40 * 1024 * 1024
    }

    static func previewItems(_ items: [ImagePieceData]) -> ArraySlice<ImagePieceData> {
        items.prefix(PhotoStackCardMetrics.maxVisibleCards)
    }

    private func bytes(_ item: ImagePieceData) -> Data? {
        item.rawData ?? item.data.flatMap { Data(base64Encoded: $0) }
    }

    func thumbnail(_ item: ImagePieceData) -> UIImage? {
        guard !Task.isCancelled, let data = bytes(item) else { return nil }
        let key = Data(SHA256.hash(data: data)) as NSData
        if let cached = thumbnails.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 780
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        thumbnails.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    func originals(_ items: [ImagePieceData]) -> ImageGalleryPayload? {
        var images: [UIImage] = []
        var titles: [String] = []
        for item in items {
            guard !Task.isCancelled else { return nil }
            guard let data = bytes(item), let image = UIImage(data: data) else { continue }
            images.append(image)
            titles.append(item.caption)
        }
        return images.isEmpty ? nil : ImageGalleryPayload(images: images, titles: titles, initialIndex: 0)
    }
}
