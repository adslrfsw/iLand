import CoreGraphics
import Foundation
import ImageIO

// Each cell uses the same 24 × 20 canvas. Its origin is the top left, including
// transparent padding. The drawing code only moves layers, never individual rows.
struct Kitten {
  enum Layer: String, Decodable, CaseIterable {
    case shoulder, chest, phoneShoulder, phoneChest, paw
    case sideEars, turnEars, flickEars, turnFlick, sideMouth, sideYawn
    case leftEars, leftTurn, leftFlick, leftTurnFlick, sideBand, sidePad
    case sideIdle, sideBlink, sideHappy, sideCheeks, forehead
    case frontEars, frontFlick, frontCheeks, frontBand, frontPads
    case eye, blink, smile, lidPixel, frontYawn
    case phone, touch, drag, swipe, release
    case centerPhone, centerTouch, centerDrag, centerSwipe, centerRelease
  }

  private struct Catalog: Decodable {
    struct ColorPair: Decodable { let patch, shadow: String }
    struct Skin: Decodable { let id, title, patch, shadow: String }
    let source: ColorPair
    let skins: [Skin]
    let layers: [[Layer]]
  }

  static let width = 24, height = 20
  let id, titleKey: String
  private let layers: [Layer: [(rect: CGRect, color: CGColor)]]

  enum AssetError: Error { case invalidCatalog, invalidImage, invalidColor(String), emptyLayer(Layer) }

  static func load(from folder: URL) throws -> [Kitten] {
    let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: folder.appending(path: "catalog.json")))
    let columns = catalog.layers.first?.count ?? 0
    let order = catalog.layers.flatMap { $0 }
    guard !catalog.skins.isEmpty,
          Set(catalog.skins.map(\.id)).count == catalog.skins.count,
          catalog.skins.allSatisfy({ $0.id.wholeMatch(of: #/[a-z][a-z0-9-]*/#) != nil && !$0.title.isEmpty }),
          catalog.layers.allSatisfy({ $0.count == columns }),
          order.count == Layer.allCases.count, Set(order) == Set(Layer.allCases)
    else { throw AssetError.invalidCatalog }

    let stride = width * columns
    let pixels = try readImage(folder.appending(path: "layers.png"), width: stride, height: height * catalog.layers.count)
    let patch = try color(catalog.source.patch), shadow = try color(catalog.source.shadow)
    guard patch != shadow, pixels.contains(patch), pixels.contains(shadow) else { throw AssetError.invalidImage }

    // At fractional offsets a filled pixel covers its edges differently from a
    // scaled bitmap. Cache the opaque runs in paint order to preserve that rule.
    var parts = [Layer: [(rect: CGRect, pixel: UInt32)]]()
    for (index, name) in order.enumerated() {
      let start = index / columns * height * stride + index % columns * width
      for y in 0..<height {
        let row = start + y * stride
        var x = 0
        while x < width {
          let pixel = pixels[row + x]
          let first = x
          repeat { x += 1 } while x < width && pixels[row + x] == pixel
          guard pixel != 0 else { continue }
          guard pixel >> 24 == 255 else { throw AssetError.invalidImage }
          let rect = CGRect(x: first, y: height - y - 1, width: x - first, height: 1)
          parts[name, default: []].append((rect, pixel))
        }
      }
      guard parts[name] != nil else { throw AssetError.emptyLayer(name) }
    }

    let colors = Set(pixels).subtracting([0])
    return try catalog.skins.map { skin in
      let fur = try color(skin.patch), shade = try color(skin.shadow)
      let palette = Dictionary(uniqueKeysWithValues: colors.map { pixel in
        let rgb = pixel == patch ? fur : pixel == shadow ? shade : pixel
        return (pixel, CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
          green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1))
      })
      let layers = parts.mapValues { $0.map { (rect: $0.rect, color: palette[$0.pixel]!) } }
      return Kitten(id: skin.id, titleKey: skin.title, layers: layers)
    }
  }

  private static func color(_ hex: String) throws -> UInt32 {
    guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let value = UInt32(hex, radix: 16)
    else { throw AssetError.invalidColor(hex) }
    return 0xff000000 | value
  }

  private static func readImage(_ url: URL, width: Int, height: Int) throws -> [UInt32] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == width, image.height == height,
          let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw AssetError.invalidImage }
    // Normalise the PNG to sRGB 0xAARRGGBB, regardless of its stored pixel format.
    let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    var pixels = [UInt32](repeating: 0, count: width * height)
    try pixels.withUnsafeMutableBytes { bytes in
      guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: format)
      else { throw AssetError.invalidImage }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return pixels
  }

  @MainActor static let bundled: [Kitten] = {
    let root = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    do { return try load(from: root.appending(path: "Kitten")) }
    catch {
      // A damaged resource must not prevent access to the user's menu items.
      NSLog("iLand could not load pet artwork: %@", String(describing: error))
      return [Kitten(id: "", titleKey: "宠物", layers: [:])]
    }
  }()

  func draw(_ layer: Layer, in context: CGContext, x: CGFloat = 0, y: CGFloat = 0,
            mirrored: Bool = false, edge: CGFloat = 0) {
    guard let runs = layers[layer] else { return }
    for run in runs {
      var rect = run.rect
      rect.origin.x = mirrored ? x + 1 - rect.maxX : x + rect.minX
      guard rect.maxX > edge else { continue }
      if rect.minX < edge {
        rect.size.width = rect.maxX - edge
        rect.origin.x = edge
      }
      rect.origin.y -= y
      context.setFillColor(run.color)
      context.fill(rect)
    }
  }
}
