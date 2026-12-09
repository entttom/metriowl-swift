import XCTest
import ImageIO
@testable import MetriOwlSupport

final class ImageSanitizerTests: XCTestCase {
    private func pixel(_ data: Data, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &buffer, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // buffer row 0 is the top of the picture
        let offset = (y * image.width + x) * 4
        return (buffer[offset], buffer[offset + 1], buffer[offset + 2])
    }

    func testRemovesExifGpsAndCameraData() throws {
        let original = makeJPEG()
        XCTAssertTrue(hasMetadata(original))
        let clean = try ImageSanitizer.sanitize(original)
        XCTAssertFalse(hasMetadata(clean.data))
        XCTAssertEqual(clean.contentType, "image/jpeg")
        XCTAssertFalse(String(decoding: clean.data, as: UTF8.self).contains("Acme"))
    }

    func testBlackRectangleIsBurntIntoThePixels() throws {
        let original = makeJPEG(width: 200, height: 100)   // white
        // the top left quarter, normalized with the origin at the top
        let clean = try ImageSanitizer.sanitize(original, redactions: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5)])
        let covered = try pixel(clean.data, x: 20, y: 20)
        let free = try pixel(clean.data, x: 180, y: 80)
        XCTAssertLessThan(Int(covered.0) + Int(covered.1) + Int(covered.2), 30, "covered area is black")
        XCTAssertGreaterThan(Int(free.0) + Int(free.1) + Int(free.2), 700, "the rest is untouched")
        let bottomLeft = try pixel(clean.data, x: 20, y: 80)
        XCTAssertGreaterThan(Int(bottomLeft.0) + Int(bottomLeft.1) + Int(bottomLeft.2), 700, "origin is the top, not the bottom")
    }

    func testLargePicturesAreScaledDownAndNeverUpscaled() throws {
        let large = makeJPEG(width: 4000, height: 3000, withMetadata: false)
        let scaled = try ImageSanitizer.sanitize(large)
        XCTAssertEqual(max(scaled.width, scaled.height), 2048)
        XCTAssertEqual(scaled.width * 3, scaled.height * 4, accuracy: 8)
        let small = try ImageSanitizer.sanitize(makeJPEG(width: 64, height: 48))
        XCTAssertEqual(small.width, 64)
        XCTAssertEqual(small.height, 48)
    }

    func testPNGStaysPNG() throws {
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let clean = try ImageSanitizer.sanitize(output as Data)
        XCTAssertEqual(clean.contentType, "image/png")
        XCTAssertEqual(clean.filenameExtension, "png")
    }

    func testGarbageIsRejected() {
        XCTAssertThrowsError(try ImageSanitizer.sanitize(Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? SupportError, .invalidImage)
        }
        XCTAssertThrowsError(try ImageSanitizer.sanitize(Data()))
    }

    func testRedactionsOutsideThePictureAreIgnored() throws {
        XCTAssertNoThrow(try ImageSanitizer.sanitize(makeJPEG(), redactions: [CGRect(x: 2, y: 2, width: 1, height: 1), CGRect(x: -1, y: -1, width: 0.5, height: 0.5), .zero]))
    }
}
