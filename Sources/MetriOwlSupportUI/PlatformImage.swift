import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// An upright picture for display (EXIF rotation applied, at most `maxEdge` pixels).
func uprightImage(from data: Data, maxEdge: Int = 1600) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxEdge,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

func pngData(from image: CGImage) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
}

#if os(iOS)
/// A picture of what the app currently shows (used for the screenshot and shake triggers).
@MainActor
func snapshotOfKeyWindow() -> Data? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windowScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard let window = windowScene?.windows.first(where: \.isKeyWindow) ?? windowScene?.windows.first else { return nil }
    let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
    let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
    return image.pngData()
}

@MainActor
func openSystemSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}
#elseif os(macOS)
@MainActor
func snapshotOfKeyWindow() -> Data? {
    guard let window = NSApplication.shared.keyWindow, let view = window.contentView,
          let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: representation)
    return representation.representation(using: .png, properties: [:])
}

@MainActor
func openSystemSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
}
#endif
