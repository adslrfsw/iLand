import AppKit

// A moonlit cove. Render each icon size from paths in a 1024-point coordinate space.
func rgb(_ hex: UInt32) -> NSColor {
  NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func drawIcon() {
  let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                          xRadius: 185, yRadius: 185)
  tile.addClip()
  NSGradient(colors: [rgb(0x131733), rgb(0x213663), rgb(0x427093)])!.draw(in: tile, angle: -70)
  func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
    let p = NSBezierPath()
    p.move(to: .init(x: x, y: y + r))
    for (dx, dy) in [(r, 0), (0, -r), (-r, 0), (0, r)] {
      p.curve(to: .init(x: x + dx, y: y + dy),
              controlPoint1: .init(x: x + dy * 0.24, y: y - dx * 0.24),
              controlPoint2: .init(x: x + dx * 0.24, y: y + dy * 0.24))
    }
    rgb(0xfff4d1).setFill()
    p.fill()
  }
  star(294, 678, 56)
  star(400, 773, 27)
  star(753, 694, 29)
  let sun = NSBezierPath(ovalIn: .init(x: 423, y: 404, width: 314, height: 314))
  NSGradient(starting: rgb(0xffac70), ending: rgb(0xffedac))!.draw(in: sun, angle: 90)
  func wave(_ y: CGFloat, _ height: CGFloat, _ color: UInt32) {
    let p = NSBezierPath()
    p.move(to: .init(x: 80, y: y))
    p.curve(to: .init(x: 944, y: y + height * 0.3),
            controlPoint1: .init(x: 405, y: y + height),
            controlPoint2: .init(x: 580, y: y - height))
    p.line(to: .init(x: 944, y: 80))
    p.line(to: .init(x: 80, y: 80))
    p.close()
    rgb(color).setFill()
    p.fill()
  }
  wave(490, 224, 0x0e203b)
  wave(396, -199, 0x80f1d2)
  wave(312, -183, 0x23b9b6)
  wave(220, -173, 0x08788e)
  let rim = NSBezierPath(roundedRect: .init(x: 105, y: 105, width: 814, height: 814),
                         xRadius: 181, yRadius: 181)
  NSColor.white.withAlphaComponent(0.16).setStroke()
  rim.lineWidth = 10
  rim.stroke()
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let pixels = size * scale
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    let factor = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: factor, y: factor)
    drawIcon()
    NSGraphicsContext.current = nil
    let suffix = scale == 2 ? "@2x" : ""
    try image.representation(using: .png, properties: [:])!.write(
      to: folder.appending(path: "icon_\(size)x\(size)\(suffix).png"))
  }
}
