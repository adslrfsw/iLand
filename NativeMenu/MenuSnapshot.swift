import AppKit
import ScreenCaptureKit

// Only onboarding and settings may request access. Collection checks existing access.
@MainActor enum MenuSnapshot {
  static func openAccess() {
    let prefs = UserDefaults.iLand
    if !CGPreflightScreenCaptureAccess() && !prefs.bool(forKey: "requestedMenuSnapshot") {
      prefs.set(true, forKey: "requestedMenuSnapshot")
      CGRequestScreenCaptureAccess()
    } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
      NSWorkspace.shared.open(url)
    }
  }

  nonisolated static func eligible(_ entry: Extra) -> Bool {
    entry.target == nil && entry.bundle != "com.yetone.magpie"
  }

  struct Item: Equatable, Sendable {
    let pid: pid_t
    let index: Int
    let frame: CGRect
    let entry: Extra?
    let number: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
      guard lhs.pid == rhs.pid, lhs.index == rhs.index, lhs.frame == rhs.frame, lhs.number == rhs.number
      else { return false }
      if let a = lhs.entry, let b = rhs.entry { return a.sameItem(as: b) }
      return lhs.entry == nil && rhs.entry == nil
    }
  }

  struct Picture {
    let entry: Extra
    let source: NSRunningApplication
    let png: String
  }

  // Query other processes off the main actor. Transfer the AX handles once
  // so the on-screen check can compare the actual elements, not just PIDs.
  @concurrent private static func candidates(_ pid: pid_t, in bounds: CGRect) async
    -> sending [(node: AXUIElement, item: Item)] {
    guard let app = NSRunningApplication(processIdentifier: pid),
      let bundle = app.bundleIdentifier, !app.isTerminated else { return [] }
    let nodes = Extra.items(pid)
    return nodes.enumerated().compactMap { index, node in
      guard let frame = MenuBridge.frame(node), bounds.contains(frame), frame.minY < bounds.minY + 40
      else { return nil }
      var entry: Extra?
      var number: String?
      if !bundle.hasPrefix("com.apple."),
        let item = Extra.identify(node, among: nodes, bundle: bundle, name: app.localizedName ?? bundle),
        eligible(item), item.app == app {
        entry = item
        let title = MenuBridge.attr(node, "AXTitle") as? String ?? ""
        number = MenuReading.number(title) ?? MenuReading.value(title: title)
      }
      return (node, Item(pid: pid, index: index, frame: frame, entry: entry, number: number))
    }
  }

  // A system-wide hit can synchronously call into our own NSViews when the
  // island covers this position. Keep every hit on the main actor, yielding
  // between probes. Saved system positions can be missing for new apps.
  private static func layout(in bounds: CGRect) async -> [Item] {
    var row = [Item]()
    var visited = Set<pid_t>()
    let left = MenuBridge.arrow(bounds)?.1 == true ? bounds.minX : bounds.midX
    var x = bounds.maxX - 4
    while x >= left {
      await Task.yield()
      if Task.isCancelled { return [] }
      let point = CGPoint(x: x, y: bounds.minY + 14)
      x -= 8
      if let known = row.first(where: { $0.frame.contains(point) }) {
        x = min(x, known.frame.minX - 4)
        continue
      }
      guard let pid = MenuBridge.hit(at: point, timeout: 0.05)?.pid,
        pid != getpid(), visited.insert(pid).inserted else { continue }
      for (node, item) in await candidates(pid, in: bounds) {
        let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard let hit = MenuBridge.hit(at: center, timeout: 0.08), hit.pid == pid,
          item.entry == nil || CFEqual(node, hit.node) else { continue }
        row.append(item)
      }
    }
    return row.sorted { ($0.pid, $0.index) < ($1.pid, $1.index) }
  }

  // On 27.2 adjacent AX frames can share up to two points of empty
  // padding. Never include shared pixels, even for a stationary pair.
  nonisolated static func crop(at index: Int, in row: [Item]) -> CGRect? {
    let frame = row[index].frame
    guard (8...160).contains(frame.width), (8...64).contains(frame.height) else { return nil }
    var left = frame.minX, right = frame.maxX
    for i in row.indices where i != index {
      let other = row[i].frame
      let overlap = other.intersection(frame)
      guard !overlap.isEmpty else { continue }
      guard overlap.width <= 2 else { return nil }
      if other.minX < left { left = max(left, other.maxX) }
      else { right = min(right, other.minX) }
    }
    guard right - left >= 8 else { return nil }
    return CGRect(x: left, y: frame.minY, width: right - left, height: frame.height)
  }

  @available(macOS 27, *)
  static func read(on screen: NSScreen, valid: () -> Bool) async -> [Picture] {
    guard let bounds = screen.displayBounds, valid(),
      let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
      valid() else { return [] }
    let before = await layout(in: bounds)
    guard before.contains(where: { $0.entry != nil }), valid() else { return [] }
    for window in content.windows where
      window.owningApplication?.bundleIdentifier == "com.apple.MenuBarAgent"
      && window.windowLayer == CGWindowLevelForKey(.mainMenuWindow)
      && window.frame.height <= 80 && window.frame.minY == bounds.minY && window.frame.midX == bounds.midX {
      let filter = SCContentFilter(desktopIndependentWindow: window)
      let scale = CGFloat(filter.pointPixelScale)
      let config = SCStreamConfiguration()
      config.width = Int(window.frame.width * scale)
      config.height = Int(window.frame.height * scale)
      config.showsCursor = false
      config.capturesAudio = false
      config.backgroundColor = .clear
      config.ignoreShadowsSingleWindow = true
      guard valid(), let strip = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
        strip.width == config.width, strip.height == config.height, valid() else { continue }
      guard before == (await layout(in: bounds)), valid() else { return [] }
      let pictures = before.indices.compactMap { index -> Picture? in
        let item = before[index]
        guard let entry = item.entry, let source = NSRunningApplication(processIdentifier: item.pid),
          !source.isTerminated, source.bundleIdentifier == entry.bundle,
          let rect = crop(at: index, in: before), window.frame.contains(rect) else { return nil }
        let pixels = rect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
          .applying(.init(scaleX: scale, y: scale))
        let safe = CGRect(x: ceil(pixels.minX), y: ceil(pixels.minY),
          width: floor(pixels.maxX) - ceil(pixels.minX), height: floor(pixels.maxY) - ceil(pixels.minY))
        guard let raw = strip.cropping(to: safe),
          let glyph = isolate(raw, scale: scale, number: item.number),
          let png = encode(glyph, scale: scale) else { return nil }
        return Picture(entry: entry, source: source, png: png)
      }
      if !pictures.isEmpty { return pictures }
    }
    return []
  }

  // Strip transparent side bearings. With a numeric title, require a
  // distinct leading glyph separated from a suffix of the expected width.
  // Ambiguous text-only tiles fall back to the app resource, never two counts.
  static func isolate(_ image: CGImage, scale: CGFloat, number: String?) -> CGImage? {
    let width = image.width, height = image.height
    guard (1...4).contains(scale), width <= 640, height <= 256,
      let context = IconResources.bitmap(width, height), let buffer = context.data else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = buffer.assumingMemoryBound(to: UInt8.self)
    let columns = (0..<width).filter { x in
      (0..<height).contains { y in bytes[4 * (y * width + x) + 3] > 24 }
    }
    guard let first = columns.first, var last = columns.last else { return nil }
    if let number {
      let expected = (number as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
      let splits = zip(columns, columns.dropFirst()).filter { end, start in
        let icon = CGFloat(end + 1 - first) / scale
        let suffix = CGFloat(last + 1 - start) / scale
        return (7...34).contains(icon) && CGFloat(start - end - 1) >= 2 * scale
          && abs(suffix - expected) <= max(4, expected * 0.22)
      }
      guard let split = splits.onlyElement else { return nil }
      last = split.0
    }
    return image.cropping(to: CGRect(x: first, y: 0, width: last - first + 1, height: height))
  }

  // Normalize to 2x. Copy the crop into its own small buffer, never serialize the strip.
  static func encode(_ crop: CGImage, scale: CGFloat) -> String? {
    guard scale >= 1, scale <= 4, crop.width <= 640, crop.height <= 256,
      IconResources.Candidate.isGlyph(crop) else { return nil }
    let factor = min(2 / scale, 320 / CGFloat(crop.width), 48 / CGFloat(crop.height))
    let width = Int((CGFloat(crop.width) * factor).rounded())
    let height = Int((CGFloat(crop.height) * factor).rounded())
    guard let context = IconResources.bitmap(width, height) else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
      png.count <= 49152 else { return nil }
    return png.base64EncodedString()
  }

  static func image(_ encoded: String) -> NSImage? {
    guard encoded.utf8.count <= 65536, let data = Data(base64Encoded: encoded),
      let rep = NSBitmapImageRep(data: data), (1...320).contains(rep.pixelsWide),
      (1...48).contains(rep.pixelsHigh), let cg = rep.cgImage else { return nil }
    let size = NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2)
    let image = NSImage(cgImage: cg, size: size)
    return needsWhiteInk(cg) ? MenuGlyphs.white(image, size: size) : image
  }

  // Compare premultiplied RGB against alpha so translucent white stays white.
  // Even a small colored status dot or a light detail rules out tinting.
  private static func needsWhiteInk(_ image: CGImage) -> Bool {
    let width = image.width, height = image.height
    guard let context = IconResources.bitmap(width, height), let data = context.data else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    var hasInk = false
    for i in stride(from: 0, to: width * height * 4, by: 4) {
      let alpha = Int(pixels[i + 3])
      guard alpha >= 32 else { continue }
      let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
      let peak = max(r, g, b)
      guard peak * 255 <= 80 * alpha, (peak - min(r, g, b)) * 255 <= 10 * alpha else { return false }
      hasInk = true
    }
    return hasInk
  }
}
