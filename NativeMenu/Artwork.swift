import AppKit
import CoreImage

enum Artwork {
  @MainActor static func appLogo(for bundle: String) -> NSImage? {
    let workspace = NSWorkspace.shared
    let icon = workspace.urlForApplication(withBundleIdentifier: bundle).map { workspace.icon(forFile: $0.path) }
      ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.icon
    guard let icon else {
      let symbol = bundle == Track.netEaseBundleID ? "music.note" : "play.rectangle.fill"
      return NSImage(systemSymbolName: symbol, accessibilityDescription: localized("无封面"))
    }
    return coverSizedIcon(icon)
  }

  // The app icon tile occupies the central 26 of 32 points. Let AppKit pick
  // the native representation for each cover size without resizing the view.
  static func coverSizedIcon(_ icon: NSImage) -> NSImage {
    let bounds = NSRect(origin: .zero, size: icon.size)
    let tile = bounds.insetBy(dx: bounds.width * 3 / 32, dy: bounds.height * 3 / 32)
    return NSImage(size: icon.size, flipped: false) { rect in
      icon.draw(in: rect, from: tile, operation: .sourceOver, fraction: 1)
      return true
    }
  }

  private static let context = CIContext(options: [.cacheIntermediates: false])
  static func color(_ data: Data) -> NSColor? {
    guard let input = CIImage(data: data), !input.extent.isEmpty else { return nil }
    let average = input.applyingFilter("CIAreaAverage", parameters: [
      kCIInputExtentKey: CIVector(cgRect: input.extent)
    ])
    var pixel = [UInt8](repeating: 0, count: 4)
    context.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                        blue: CGFloat(pixel[2]) / 255, alpha: 1)
    guard color.saturationComponent > 0.06 else { return nil }
    return NSColor(calibratedHue: color.hueComponent, saturation: min(0.65, color.saturationComponent * 1.6),
                   brightness: 1, alpha: 1)
  }
}
