import AppKit
import zlib

// Synthetic qCompress record. No third-party artwork is bundled.
func checkEmbeddedIcon() {
  let payload: [UInt8] = [0, 0, 1, 0, 1, 0] + Array(repeating: 0, count: 90)
  var size = compressBound(uLong(payload.count))
  var buffer = [UInt8](repeating: 0, count: Int(size))
  precondition(compress(&buffer, &size, payload, uLong(payload.count)) == Z_OK)
  var record = "app.ico".data(using: .utf16BigEndian)!
  for length in [Int(size) + 4, payload.count] {
    record.append(contentsOf: withUnsafeBytes(of: UInt32(length).bigEndian) { Array($0) })
  }
  record.append(contentsOf: buffer.prefix(Int(size)))
  precondition(IconResources.embeddedIcon(in: record) == Data(payload))
  precondition(IconResources.embeddedIcon(in: record.dropLast()) == nil)
  precondition(IconResources.embeddedIcon(in: Data()) == nil)
  record[record.endIndex - 1] ^= 1
  precondition(IconResources.embeddedIcon(in: record) == nil)
}

checkEmbeddedIcon()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let bundle = root.appendingPathComponent("QuartzDemo.app")
let resources = bundle.appendingPathComponent("Contents/Resources/images")
try fm.createDirectory(at: resources, withIntermediateDirectories: true)

func fixture(_ file: String, extent: Int, opaque: Bool = false) throws {
  let ctx = CGContext(
    data: nil, width: extent, height: extent, bitsPerComponent: 8, bytesPerRow: extent * 4,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let rect = CGRect(x: 0, y: 0, width: extent, height: extent)
  ctx.clear(rect)
  ctx.setFillColor(gray: 0, alpha: 1)
  if opaque { ctx.fill(rect) } else { ctx.fillEllipse(in: rect.insetBy(dx: 4, dy: 4)) }
  let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(
    using: .png, properties: [:])!
  try data.write(to: resources.appendingPathComponent(file))
}

try fixture("StatusIcon.png", extent: 20, opaque: true)
try fixture("QuartzDemoTemplate@2x.png", extent: 36)
try fixture("QuartzDemoTemplate.png", extent: 18)
try fixture("statusbar_offline.png", extent: 20)
try fixture("toolbarMenuBarIcon.png", extent: 20)
try fixture("OtherTrayIcon.png", extent: 20)

// An original transparent circle in a two-node Qt resource collection.
func qtArchive(_ image: Data) -> Data {
  func word(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
  }
  let name = "Status_Bar_Icon@2x.png".data(using: .utf16BigEndian)!
  let names = Data([0, UInt8(name.count / 2)]) + word(0) + name
  let payload = word(image.count) + image
  let table = 24 + payload.count
  var archive = Data("qres".utf8)
  for value in [3, table + names.count, 24, table, 0] { archive += word(value) }
  archive += payload
  archive += names
  archive += word(0) + Data([0, 2]) + word(1) + word(1)
  archive += Data(count: 8)
  archive += word(0) + Data([0, 0, 0, 0, 0, 1]) + word(0)
  archive += Data(count: 8)
  return archive
}

Task { @MainActor in
  let sample = Data([137,80,78,71,13,10,26,10,1,2,3,4])
  let checksum = sample.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(sample.count)) }
  let packed = Data([1,2,3]) + sample + Data([4,5])
  precondition(IconResources.embeddedPNG(in: packed, size: sample.count, checksum: checksum) == sample)
  precondition(IconResources.embeddedPNG(in: packed.dropLast(3), size: sample.count, checksum: checksum) == nil)
  precondition(IconResources.embeddedPNG(in: packed, size: sample.count, checksum: 0) == nil)
  let choices = await IconResources.shared.candidates(in: bundle)
  let files = choices.compactMap { $0.file?.lastPathComponent }
  precondition(
    files == [
      "StatusIcon.png", "QuartzDemoTemplate@2x.png", "QuartzDemoTemplate.png", "OtherTrayIcon.png",
    ])
  let selected = choices.lazy.compactMap { $0.load() }.first
  precondition(selected?.size == NSSize(width: 18, height: 18))
  precondition(IconResources.rank("CoolMenuBarIcon", brand: "Mouse") > 0)
  precondition(IconResources.rank("StatusItemIcon-0", brand: "Demo") > 0)
  let archive = resources.deletingLastPathComponent().appending(path: "quartzdemo.rcc")
  let png = try! Data(contentsOf: resources.appending(path: "QuartzDemoTemplate@2x.png"))
  let bytes = qtArchive(png)
  try! bytes.write(to: archive)
  let quick = await IconResources.shared.primaryTemplate(in: bundle)
  precondition(quick?.load()?.size == selected?.size && quick?.source == archive)
  let stamp = await IconResources.revision(of: bundle, file: archive)
  try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: archive.path)
  let updated = await IconResources.revision(of: bundle, file: archive)
  precondition(stamp != updated)
  let embedded = await IconResources.shared.candidates(in: bundle)
  guard let first = embedded.first, first.name == "Status_Bar_Icon@2x.png",
        first.load()?.size == selected?.size else {
    print("FAIL: Qt status image must win over a generic template at its logical size")
    exit(1)
  }
  for broken in [bytes.dropLast(), bytes.prefix(16), qtArchive(Data(count: 64))] {
    try! broken.write(to: archive)
    let fallback = await IconResources.shared.candidates(in: bundle)
    precondition(fallback.lazy.compactMap { $0.load() }.first?.size == selected?.size)
  }
  print("PASS: Qt status PNG, Retina scale and fallback after incomplete resources")
  try! fm.removeItem(at: root)
  print("PASS: ranking, transparency, Retina size and fallback")
  for path in CommandLine.arguments.dropFirst() {
    let options = await IconResources.shared.candidates(in: URL(fileURLWithPath: path))
    var result = "no match"
    for option in options.prefix(32) {
      if let image = option.load() {
        result = "\(option.file?.lastPathComponent ?? option.name) \(image.size)"
        break
      }
    }
    print(URL(fileURLWithPath: path).lastPathComponent, result)
  }
  exit(0)
}
app.run()
