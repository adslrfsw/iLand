import AppKit

// Test the same template PNG lookup a third-party app would use.
let folder = URL(filePath: CommandLine.arguments[1])

func render(_ name: String, pixels: Int, draw: (CGContext) -> Void) throws {
  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
  context.scaleBy(x: CGFloat(pixels) / 16, y: CGFloat(pixels) / 16)
  context.setLineCap(.round)
  context.setLineJoin(.round)
  context.setLineWidth(1.5)
  draw(context)
  try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
}

func pill(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat) {
  ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
  ctx.fillPath()
}

for scale in [1, 2] {
  let suffix = scale == 1 ? "" : "@2x"
  for size in [16, 32, 128, 256, 512] {
    try render("Lab.iconset/icon_\(size)x\(size)\(suffix).png", pixels: size * scale) { ctx in
      ctx.setFillColor(red: 0.10, green: 0.15, blue: 0.24, alpha: 1)
      pill(ctx, CGRect(x: 1.5, y: 1.5, width: 13, height: 13), radius: 3.1)
      ctx.setFillColor(gray: 1, alpha: 1)
      pill(ctx, CGRect(x: 3.5, y: 9.7, width: 9, height: 1.6), radius: 0.8)
      for i in 0..<3 {
        if i == 1 { ctx.setFillColor(red: 1, green: 0.63, blue: 0.24, alpha: 1) }
        let x = 3.6 + CGFloat(i) * 3.35
        pill(ctx, CGRect(x: x, y: i == 1 ? 4.2 : 6.3, width: 2.1, height: 2.1), radius: 0.7)
        ctx.setFillColor(gray: 1, alpha: 1)
      }
    }
  }
  try render("menu\(suffix).png", pixels: 16 * scale) { ctx in
    ctx.strokeEllipse(in: CGRect(x: 1, y: 1, width: 14, height: 14))
    for y in [5, 8, 11] {
      ctx.move(to: CGPoint(x: 5, y: y))
      ctx.addLine(to: CGPoint(x: 11, y: y))
      ctx.strokePath()
    }
  }
  try render("popover\(suffix).png", pixels: 16 * scale) { ctx in
    pill(ctx, CGRect(x: 1, y: 4, width: 14, height: 10.5), radius: 3)
    ctx.addLines(between: [CGPoint(x: 4, y: 5), CGPoint(x: 4, y: 1), CGPoint(x: 9, y: 5)])
    ctx.fillPath()
    ctx.clear(CGRect(x: 4, y: 8, width: 8, height: 2))
  }
  try render("meter\(suffix).png", pixels: 16 * scale) { ctx in
    for i in 0..<3 {
      pill(ctx, CGRect(x: 1.5 + CGFloat(i) * 5, y: 2, width: 3, height: CGFloat(i * 4 + 4)), radius: 1)
    }
  }
  try render("pair\(suffix).png", pixels: 16 * scale) { ctx in
    for x in [1, 9] { pill(ctx, CGRect(x: x, y: 2, width: 6, height: 12), radius: 2) }
  }
}
