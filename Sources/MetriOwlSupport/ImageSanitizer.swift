import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture after the SDK has re-encoded it.
public struct SanitizedImage: Sendable, Equatable {
    public let data: Data
    /// `image/jpeg` or `image/png`.
    public let contentType: String
    public let width: Int
    public let height: Int

    public var filenameExtension: String { contentType == "image/png" ? "png" : "jpg" }
}

/// Re-encodes pictures before the upload: no EXIF (GPS, device, time), no XMP, no comments, no embedded thumbnails, rotated
/// upright, longest edge at most 2048 pixels, and black rectangles burnt in where the user covered something.
///
/// The server cleans pictures too, but only the SDK can make sure that a blacked-out area is really gone: the covered
/// pixels are replaced before the picture leaves the device.
public enum ImageSanitizer {
    public static let maxEdge = 2048
    /// The server accepts 8 MB per picture; stay well below.
    static let maxBytes = 7_000_000

    /// - Parameters:
    ///   - data: JPEG, PNG, HEIC or anything else ImageIO reads.
    ///   - redactions: Rectangles to black out in normalized coordinates (0…1, origin top left) of the *upright* picture.
    public static func sanitize(_ data: Data, redactions: [CGRect] = [], maxEdge: Int = ImageSanitizer.maxEdge) throws -> SanitizedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw SupportError.invalidImage
        }
        let sourceType = CGImageSourceGetType(source) as String?
        let wantsPNG = sourceType == UTType.png.identifier

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let longest = max(pixelWidth, pixelHeight)
        guard longest > 0 else { throw SupportError.invalidImage }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxEdge, longest),
        ]
        guard let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SupportError.invalidImage
        }

        let width = upright.width
        let height = upright.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw SupportError.invalidImage }

        // Opaque background first: transparent pixels would turn black in a JPEG.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(upright, in: CGRect(x: 0, y: 0, width: width, height: height))

        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for redaction in redactions {
            let clipped = redaction.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { continue }
            // CoreGraphics counts from the bottom; the normalized rectangles count from the top.
            // Spelled out in CGFloat: mixing CGFloat and Double here is ambiguous for the Swift 6.2 compiler (Xcode 26).
            let pixelWidth = CGFloat(width)
            let pixelHeight = CGFloat(height)
            let left: CGFloat = (clipped.minX * pixelWidth).rounded(.down)
            let bottom: CGFloat = ((1 - clipped.maxY) * pixelHeight).rounded(.down)
            let boxWidth: CGFloat = (clipped.width * pixelWidth).rounded(.up) + 1
            let boxHeight: CGFloat = (clipped.height * pixelHeight).rounded(.up) + 1
            let rect = CGRect(x: left, y: bottom, width: boxWidth, height: boxHeight)
            context.fill(rect)
        }

        guard let flat = context.makeImage() else { throw SupportError.invalidImage }

        if wantsPNG, let png = encode(flat, type: UTType.png, quality: nil), png.count <= maxBytes {
            return SanitizedImage(data: png, contentType: "image/png", width: width, height: height)
        }
        var quality = 0.85
        while true {
            guard let jpeg = encode(flat, type: UTType.jpeg, quality: quality) else { throw SupportError.invalidImage }
            if jpeg.count <= maxBytes || quality <= 0.4 {
                return SanitizedImage(data: jpeg, contentType: "image/jpeg", width: width, height: height)
            }
            quality -= 0.15
        }
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        // Only pixels and (for JPEG) the compression quality are passed: no source properties, so nothing else is written.
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
