import AppKit

@MainActor final class MenuGlyphs {
  // Ordinary icons and the embedded Clash tray have different source files.
  private enum Key: Hashable { case item(String), clashTray }
  private final class Asset {
    let url: URL
    let pid: pid_t?
    var file: URL
    var revision = [Date?]()
    var loading: Task<Void, Never>?
    var image: NSImage?
    var fallback: NSImage?
    var raster: (scale: CGFloat, image: NSImage)?

    init(_ url: URL, _ pid: pid_t?) {
      self.url = url
      self.pid = pid
      file = url.appending(path: "Contents/Resources")
    }
  }

  private var resources = [Key: Asset]()
  private var usage: NSImage?
  private var usageValues = [Reading]()

  func prepare(_ entry: Extra) async {
    _ = await asset(entry, key: .item(entry.bundle))
  }

  private func asset(_ entry: Extra, key: Key, quick: Bool = false) async -> Asset? {
    guard entry.target == nil, entry.menuSymbol == nil, entry.bundle != "com.yetone.magpie" else { return nil }
    let app = entry.app
    guard let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundle)
    else { return nil }
    let pid = app?.processIdentifier
    // Another request may finish or replace the asset while checking the file.
    let previous = resources[key]
    let stamp = await IconResources.revision(of: url, file: previous?.file)
    if let current = resources[key], current.url == url, current.pid == pid,
      current !== previous || current.loading != nil || current.revision == stamp {
      await current.loading?.value
      return current
    }
    let asset = Asset(url, pid)
    resources[key] = asset
    asset.loading = Task {
      await Self.load(asset, key: key, quick: quick)
      // Keep full-color fallbacks out of the native drag overlay.
      if asset.image == nil, case .item = key {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 20, height: 20)
        asset.fallback = icon
      }
      asset.revision = await IconResources.revision(of: url, file: asset.file)
      asset.loading = nil
    }
    await asset.loading?.value
    return asset
  }

  private static func load(_ asset: Asset, key: Key, quick: Bool) async {
    let icons = IconResources.shared
    let url = asset.url
    if key == .clashTray {
      asset.file = url.appending(path: "Contents/MacOS/clash-verge")
      if let data = await icons.clashTray(at: asset.file), let image = NSImage(data: data), image.isValid {
        asset.image = white(image, size: NSSize(width: 22, height: 22))
      }
      return
    }
    if quick, let primary = await icons.primaryTemplate(in: url), let image = primary.load() {
      asset.file = primary.source
      asset.image = white(image)
      return
    }
    for choice in await icons.candidates(in: url).prefix(32) {
      guard let image = choice.load() else { continue }
      asset.file = choice.source
      asset.image = white(image)
      return
    }
    guard key == .item("com.Snipaste") else { return }
    asset.file = url.appending(path: "Contents/MacOS/Snipaste")
    if let data = await icons.snipasteIcon(at: asset.file),
      let icon = NSImage(data: data),
      let rep = icon.representations.first(where: { $0.pixelsWide == 32 && $0.pixelsHigh == 32 })
        as? NSBitmapImageRep,
      let cg = rep.cgImage, IconResources.Candidate.isGlyph(cg)
    {
      asset.image = white(NSImage(cgImage: cg, size: NSSize(width: 16, height: 16)))
    }
  }

  static func white(_ source: NSImage) -> NSImage {
    // Preserve the logical point size, including padding in template assets.
    let scale = min(1, 64 / source.size.width, 22 / source.size.height)
    let size = NSSize(
      width: round(source.size.width * scale), height: round(source.size.height * scale))
    return white(source, size: size)
  }

  static func white(_ source: NSImage, size: NSSize) -> NSImage {
    NSImage(size: size, flipped: false) { rect in
      source.draw(in: rect)
      NSColor.white.setFill()
      rect.fill(using: .sourceIn)
      return true
    }
  }

  static func symbol(_ name: String) -> NSImage {
    let image =
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
      ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)!
    return white(image)
  }

  private struct Reading: Equatable {
    enum Mark { case terminal, flower, other }
    let mark: Mark
    let value: Int

    static func parse(_ help: String) -> [Reading] {
      help.components(separatedBy: "\n\n").compactMap { section -> Reading? in
        guard let title = section.split(separator: "\n").first?.lowercased(),
          let match = section.firstMatch(of: #/(?:已用|[Uu]sed)\s*(\d{1,3})%/#),
          let value = Int(match.1)
        else { return nil }
        let mark: Mark
        if title.hasPrefix("chatgpt") || title.hasPrefix("codex") {
          mark = .terminal
        } else if title.hasPrefix("univibe") {
          mark = .flower
        } else {
          mark = .other
        }
        return Reading(mark: mark, value: value)
      }.prefix(2).map { $0 }
    }

    func drawMark(in ctx: CGContext, at x: CGFloat) {
      ctx.saveGState()
      defer { ctx.restoreGState() }
      ctx.translateBy(x: x + 7, y: 11)
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.setStrokeColor(NSColor.white.cgColor)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      switch mark {
      case .terminal:
        ctx.fillEllipse(in: CGRect(x: -6.5, y: -6.5, width: 13, height: 13))
        for i in 0..<8 {
          let a = CGFloat(i) * CGFloat.pi / 4
          ctx.fillEllipse(
            in: CGRect(x: cos(a) * 3.7 - 3.3, y: sin(a) * 3.7 - 3.3, width: 6.6, height: 6.6))
        }
        ctx.setBlendMode(.destinationOut)
        ctx.setLineWidth(1.25)
        ctx.addLines(between: [
          .init(x: -3.4, y: 1.9), .init(x: -2.2, y: 0), .init(x: -3.4, y: -1.9),
        ])
        ctx.move(to: .init(x: 0.25, y: -1.9))
        ctx.addLine(to: .init(x: 3.15, y: -1.9))
        ctx.strokePath()
      case .flower:
        ctx.addPath(
          CGPath(
            roundedRect: CGRect(x: -7, y: -7, width: 14, height: 14), cornerWidth: 3.4,
            cornerHeight: 3.4, transform: nil))
        ctx.fillPath()
        ctx.setBlendMode(.destinationOut)
        ctx.setLineWidth(0.77)
        for _ in 0..<6 {
          ctx.strokeEllipse(in: CGRect(x: 0.2, y: -1.28, width: 5.36, height: 2.56))
          ctx.rotate(by: .pi / 3)
        }
      case .other:
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: -5, y: -5, width: 10, height: 10))
      }
    }
  }

  private func meter(_ entry: Extra) -> NSImage? {
    guard let app = entry.app else {
      usage = nil
      usageValues = []
      return nil
    }
    guard let node = Extra.items(app.processIdentifier).first,
      let help = MenuBridge.attr(node, "AXHelp") as? String
    else { return usage }
    let readings = Reading.parse(help)
    guard !readings.isEmpty else { return nil }
    if readings == usageValues { return usage }
    usageValues = readings
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .init(rawValue: 0.12)),
      .foregroundColor: NSColor.white,
    ]
    let labels = readings.map { NSAttributedString(string: "\($0.value)%", attributes: attributes) }
    let natural =
      labels.reduce(CGFloat(0)) { $0 + 19 + $1.size().width } + CGFloat(readings.count - 1) * 9
    let width = min(106, ceil(natural))
    usage = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      ctx.saveGState()
      defer { ctx.restoreGState() }
      ctx.scaleBy(x: min(1, width / natural), y: 1)
      var x: CGFloat = 0
      for (reading, label) in zip(readings, labels) {
        reading.drawMark(in: ctx, at: x)
        label.draw(at: NSPoint(x: x + 19, y: round((22 - label.size().height) / 2) - 0.5))
        x += 28 + label.size().width
      }
      return true
    }
    return usage
  }

  // A surrogate, monogram or multi-item glyph would flash a different image.
  func dragTemplate(_ entry: Extra, scale: CGFloat) async -> NSImage? {
    guard !entry.hasKnownSiblings, !Task.isCancelled else { return nil }
    var source: Asset?
    if entry.bundle == "io.github.clash-verge-rev.clash-verge-rev" {
      source = await asset(entry, key: .clashTray)
    }
    if source?.image == nil { source = await asset(entry, key: .item(entry.bundle), quick: true) }
    guard let source, let image = source.image, !Task.isCancelled else { return nil }
    if let raster = source.raster, raster.scale == scale { return raster.image }
    let result = Self.rasterize(image, scale: scale)
    source.raster = (scale, result)
    return result
  }

  // Unread text widens the slot but the two bubbles remain at its leading edge.
  static func dragOffset(bundle: String, width: CGFloat) -> CGFloat {
    bundle == "com.tencent.xinWeChat" ? -max(0, width - 44) / 2 : 0
  }

  // Match edge luminance with and without the native glyph underneath.
  static func rasterize(_ image: NSImage, scale: CGFloat) -> NSImage {
    let width = Int((image.size.width * scale).rounded())
    let height = Int((image.size.height * scale).rounded())
    guard let context = IconResources.bitmap(width, height), let data = context.data else { return image }
    context.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: CGRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    let pixels = data.assumingMemoryBound(to: SIMD4<UInt8>.self)
    for i in 0..<(width * height) {
      let ink = Double(pixels[i].w) / 255
      let coverage = max(ink, min(1, (ink - 0.38) * 10 + 0.5))
      // Premultiplied RGBA. Keep the edge dim without broadening white strokes.
      let gray = UInt8(232 * ink + 42 * (coverage - ink))
      pixels[i] = SIMD4(gray, gray, gray, UInt8(255 * coverage))
    }
    guard let result = context.makeImage() else { return image }
    return NSImage(cgImage: result, size: image.size)
  }

  func image(_ entry: Extra, live: LiveItems) -> NSImage {
    if let t = entry.target {
      if t.stats { return Self.symbol(t == .cpu ? "cpu" : "arrow.up.arrow.down") }
      if let image = live.icon(t, live.state(t)) { return image }
    }
    if let symbol = entry.menuSymbol { return Self.symbol(symbol) }
    if let native = resources[.item(entry.bundle)]?.image { return native }
    switch entry.bundle {
    case "com.yetone.magpie": return meter(entry) ?? Self.symbol("chart.bar.fill")
    case "uk.whatcable.whatcable": return Self.symbol("cable.connector")
    case "com.Snipaste": return Self.symbol("scissors")
    case "com.tencent.xinWeChat": return Self.symbol("bubble.left.and.bubble.right.fill")
    default:
      if let icon = resources[.item(entry.bundle)]?.fallback { return icon }
      let initial = String(entry.name.prefix(1)).uppercased()
      return NSImage(size: NSSize(width: 24, height: 22), flipped: false) { rect in
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = (initial as NSString).size(withAttributes: attrs)
        (initial as NSString).draw(
          at: .init(x: round((24 - size.width) / 2), y: 1), withAttributes: attrs)
        return true
      }
    }
  }
}

@MainActor final class DragPreview {
  private let panel: NSPanel
  private let icon = NSImageView()
  private var loading: Task<Void, Never>?
  private var fallback: Task<Void, Error>?
  var image: NSImage? { icon.image }

  init() {
    panel = .dragPreview(icon, size: CGSize(width: 112, height: 36), shadow: 0.85)
    icon.imageScaling = .scaleNone
  }
  func begin(_ pick: Task<Extra.Hit?, Never>, owner: Launcher) {
    end()
    loading = Task {
      let selected = await pick.value?.entry
      guard !Task.isCancelled else { return }
      guard let entry = selected else {
        icon.image = MenuGlyphs.symbol("menubar.rectangle")
        return
      }
      // Show one image per gesture. A slow catalog may finish after the
      // fallback is visible, in which case only the saved row gets the result.
      fallback = Task {
        try await Task.sleep(for: .milliseconds(120))
        icon.image = owner.glyphs.image(entry, live: owner.live)
      }
      await owner.glyphs.prepare(entry)
      guard !Task.isCancelled, image == nil else { return }
      fallback?.cancel()
      icon.image = owner.glyphs.image(entry, live: owner.live)
    }
  }
  func move(to p: CGPoint, inside: Bool) {
    panel.alphaValue = inside ? 0.94 : 0.72
    panel.setFrameOrigin(CGPoint(
      x: p.x - panel.frame.width / 2, y: p.y - panel.frame.height / 2))
    if !panel.isVisible { panel.orderFrontRegardless() }
  }
  func end() {
    loading?.cancel()
    loading = nil
    fallback?.cancel()
    fallback = nil
    panel.orderOut(nil)
    icon.image = nil
  }
}
