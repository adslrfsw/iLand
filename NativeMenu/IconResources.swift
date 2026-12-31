import AppKit
import zlib

/// Only index a bundle explicitly selected by the user. No code in it is executed.
actor IconResources {
  static let shared = IconResources()

  static func revision(of app: URL, file: URL?) async -> [Date?] {
    guard let file else { return [] }
    return [app, file].map { url in
      // A URL from a directory enumerator can carry stale resource values.
      try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }
  }

  static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
    guard width > 0, height > 0 else { return nil }
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
  }

  struct Candidate: Sendable {
    let name: String
    let container: URL
    let file: URL?
    let score: Int
    var embeddedPNG: Data?
    var catalog: URL?
    var source: URL { file ?? catalog ?? container }

    @MainActor func load() -> NSImage? {
      let image: NSImage?
      if let embeddedPNG {
        image = NSImage(data: embeddedPNG)
      } else if let file {
        image = NSImage(contentsOf: file)
      } else {
        image = Bundle(url: container)?.image(forResource: name)?.copy() as? NSImage
      }
      guard let image, image.isValid, image.size.width > 0, image.size.height > 0 else {
        return nil
      }
      let filename = file?.lastPathComponent ?? name
      if (filename as NSString).deletingPathExtension.hasSuffix("@2x"),
        let rep = image.representations.first, rep.pixelsHigh > 0
      {
        image.size = NSSize(width: CGFloat(rep.pixelsWide) / 2, height: CGFloat(rep.pixelsHigh) / 2)
      }
      let size = image.size
      guard size.height >= 8, size.height <= 64, size.width / size.height >= 0.35,
        size.width / size.height <= 2.5
      else { return nil }
      image.isTemplate = false
      guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
        Self.isGlyph(cg)
      else { return nil }
      return image
    }

    // Require both ink and transparent space. A solid tile loses all detail when tinted.
    static func isGlyph(_ image: CGImage) -> Bool {
      let side = 32
      guard let context = bitmap(side, side), let data = context.data else { return false }
      let rect = CGRect(x: 0, y: 0, width: side, height: side)
      context.clear(rect)
      context.draw(image, in: rect)
      let pixels = data.assumingMemoryBound(to: UInt8.self)
      var ink = 0
      var clear = 0
      for offset in stride(from: 3, to: side * side * 4, by: 4) {
        if pixels[offset] > 100 { ink += 1 }
        if pixels[offset] < 28 { clear += 1 }
      }
      return ink >= 24 && clear >= 180
    }
  }

  static func rank(_ name: String, brand: String) -> Int {
    func normalized(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    let key = normalized(name), app = normalized(brand)
    guard !key.isEmpty,
      ![
        "appicon", "onboarding", "toolbar", "screenshot", "preview", "tutorial", "settings",
        "badge", "notification", "warning", "error", "disabled", "dimmed", "offline",
        "disconnected", "connecting", "paused", "animation", "highlighted", "selected", "sync",
        "alert", "unread", "update",
      ].contains(where: key.contains)
    else { return 0 }
    let base = key.hasSuffix("template") ? String(key.dropLast(8)) : key
    if !app.isEmpty && base == app && key.hasSuffix("template") { return 108 }
    let names = [
      "statusitemicon", "statusbaricon", "statusicon", "menubaricon", "trayicon", "icontray",
      "iconmenubar", "iconstatusbar", "menubarextra", "menubar", "tray", "statusitem", "statusbar",
    ]
    if names.contains(base) { return 110 }
    func matches(_ suffixes: [String]) -> Bool {
      suffixes.contains { suffix in base.hasSuffix(suffix) && names.contains(String(base.dropLast(suffix.count))) }
    }
    if matches(["0", "normal", "default"]) { return 100 }
    if names.prefix(8).contains(where: base.hasSuffix) { return 95 }
    if matches(["dark", "light", "white", "black"]) { return 90 }
    if key.hasSuffix("template"), names.contains(where: base.contains) { return 80 }
    return 0
  }

  private func catalog(_ url: URL) -> [String] {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/assetutil"),
      let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
      info.isSymbolicLink == false, let size = info.fileSize, size <= 96 * 1024 * 1024
    else { return [] }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/assetutil")
    task.arguments = ["--info", url.path]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return [] }
    let deadline = DispatchWorkItem { if task.isRunning { task.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deadline)
    defer {
      deadline.cancel()
      try? pipe.fileHandleForReading.close()
    }
    var data = Data()
    while let chunk = try? pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
      data.append(chunk)
      if data.count > 12 * 1024 * 1024 {
        task.terminate()
        return []
      }
    }
    task.waitUntilExit()
    guard task.terminationStatus == 0,
      let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return rows.compactMap { row in
      guard row["Opaque"] as? Bool != true, let name = row["Name"] as? String,
        name.count <= 100, !name.contains("/")
      else { return nil }
      return name
    }
  }

  // A cold drag has only a few frames before the original glyph fades.
  // Try the app's namesake Qt archive before enumerating other resources.
  func primaryTemplate(in app: URL) -> Candidate? {
    let brand = app.deletingPathExtension().lastPathComponent
    let archive = app.appending(path: "Contents/Resources/").appending(path: brand.lowercased() + ".rcc")
    guard let info = try? archive.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]),
      info.isSymbolicLink == false, info.isRegularFile == true, let size = info.fileSize,
      (24...16 * 1024 * 1024).contains(size) else { return nil }
    let matches = Self.qtIcons(in: archive, brand: brand).filter { $0.score == 111 }
    return matches.count == 1 ? matches.first : nil
  }

  func candidates(in app: URL) -> [Candidate] {
    let root = app.appending(path: "Contents/Resources", directoryHint: .isDirectory)
    let brand = app.deletingPathExtension().lastPathComponent
    let keys: [URLResourceKey] = [
      .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .isRegularFileKey,
    ]
    guard
      let files = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles])
    else { return [] }
    var choices = [Candidate]()
    func consider(_ name: String, in container: URL, file: URL? = nil, catalog: URL? = nil, adjustment: Int = 0) {
      let score = Self.rank(name, brand: brand)
      guard score > 0 else { return }
      choices.append(Candidate(name: name, container: container, file: file, score: score + adjustment, catalog: catalog))
    }
    var catalogs = [URL]()
    var qtBudget = 32 * 1024 * 1024
    let resourceKeys = Set(keys)
    for _ in 0..<5000 {
      guard let url = files.nextObject() as? URL else { break }
      guard let info = try? url.resourceValues(forKeys: resourceKeys), info.isSymbolicLink == false
      else { continue }
      if info.isDirectory == true {
        if files.level >= 5 || ["lproj", "app", "framework"].contains(url.pathExtension)
          || url.lastPathComponent == "node_modules"
        {
          files.skipDescendants()
        }
        continue
      }
      guard info.isRegularFile == true else { continue }
      if url.lastPathComponent == "Assets.car" {
        catalogs.append(url)
        continue
      }
      if files.level == 1, url.pathExtension == "rcc", let size = info.fileSize,
        (24...16 * 1024 * 1024).contains(size), size <= qtBudget {
        qtBudget -= size
        choices += Self.qtIcons(in: url, brand: brand)
        continue
      }
      guard ["png", "pdf"].contains(url.pathExtension.lowercased()),
        (info.fileSize ?? 0) < 2 * 1024 * 1024
      else { continue }
      var name = url.deletingPathExtension().lastPathComponent
      let retina = name.hasSuffix("@2x")
      if retina { name.removeLast(3) }
      consider(name, in: app, file: url, adjustment: retina ? 1 : 0)
    }
    let main = root.appending(path: "Assets.car")
    let common = [
      "StatusIcon", "StatusBarIcon", "StatusItemIcon", "MenuBarIcon", "TrayIcon",
      "TrayIconTemplate", "MenuBarIconTemplate", "StatusBarIconTemplate", "StatusIconTemplate",
      "menubar", "trayTemplate",
    ]
    for url in ([main] + catalogs.filter { $0.path != main.path }.sorted { $0.path < $1.path })
      .prefix(4)
    {
      let parent = url.deletingLastPathComponent()
      let container =
        parent.path == root.path
        ? app
        : (parent.lastPathComponent == "Resources"
          ? parent.deletingLastPathComponent().deletingLastPathComponent() : parent)
      guard container == app || container.pathExtension == "bundle" else { continue }
      let names = catalog(url)
      for name in Set(names + (names.isEmpty && container == app ? common : [])) {
        consider(name, in: container, catalog: url, adjustment: container == app ? 0 : -8)
      }
    }
    return choices.sorted { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score > rhs.score }
      if lhs.name != rhs.name { return lhs.name < rhs.name }
      return (lhs.file ?? lhs.container).path < (rhs.file ?? rhs.container).path
    }
  }
}

private extension Data {
  func bigEndianInt(at offset: Int, length: Int = 4) -> Int {
    self[offset..<(offset + length)].reduce(0) { ($0 << 8) | Int($1) }
  }
}

extension IconResources {
  // Qt v3 resources (including WeChat) store file names separately from their
  // contents. Read only uncompressed status PNGs, without loading Qt or app code.
  private static func qtIcons(in url: URL, brand: String) -> [Candidate] {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      data.count >= 24, data.starts(with: "qres".utf8) else { return [] }
    let tree = data.bigEndianInt(at: 8), payload = data.bigEndianInt(at: 12), names = data.bigEndianInt(at: 16)
    let recordSize = 22
    guard data.bigEndianInt(at: 4) == 3, payload >= 24, payload < names, names < tree, tree < data.count,
      (data.count - tree).isMultiple(of: recordSize), (data.count - tree) / recordSize <= 5000
    else { return [] }
    var icons = [Candidate]()
    for node in stride(from: tree, to: data.count, by: recordSize) {
      guard data.bigEndianInt(at: node + 4, length: 2) == 0 else { continue } // skip directories and compressed records
      let key = names + data.bigEndianInt(at: node)
      guard key + 6 <= tree else { continue }
      let count = data.bigEndianInt(at: key, length: 2) * 2
      guard count <= 200, key + 6 + count <= tree,
        let name = String(data: data[(key + 6)..<(key + 6 + count)], encoding: .utf16BigEndian),
        name.lowercased().hasSuffix(".png") else { continue }
      var stem = String(name.dropLast(4))
      let retina = stem.hasSuffix("@2x")
      if retina { stem.removeLast(3) }
      let score = rank(stem, brand: brand)
      let start = payload + data.bigEndianInt(at: node + 10) + 4
      guard score > 0, start <= names else { continue }
      let length = data.bigEndianInt(at: start - 4)
      guard (33...262144).contains(length), start + length <= names,
        data[start...].starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
        (8...128).contains(data.bigEndianInt(at: start + 16)), (8...128).contains(data.bigEndianInt(at: start + 20))
      else { continue }
      icons.append(Candidate(name: name, container: url, file: nil, score: score + (retina ? 1 : 0),
                             embeddedPNG: data.subdata(in: start..<(start + length))))
      if icons.count == 32 { break }
    }
    return icons
  }
}

extension IconResources {
  private func binary(at url: URL, maxMiB: Int) -> Data? {
    guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
      info.isRegularFile == true, info.isSymbolicLink == false,
      let size = info.fileSize, size <= maxMiB * 1024 * 1024 else { return nil }
    return try? Data(contentsOf: url, options: .mappedIfSafe)
  }

  // Clash Verge ships its monochrome tray artwork inside its executable.
  // Match the known asset, never an arbitrary PNG from a different build.
  func clashTray(at url: URL) -> Data? {
    guard let data = binary(at: url, maxMiB: 96) else { return nil }
    return Self.embeddedPNG(in: data, size: 7249, checksum: 0xc984b323)
  }

  static func embeddedPNG(in data: Data, size: Int, checksum: uLong) -> Data? {
    let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
    var cursor = data.startIndex
    for _ in 0..<128 {
      guard let match = data.range(of: signature, in: cursor..<data.endIndex),
        size >= signature.count, size <= data.endIndex - match.lowerBound else { break }
      let image = data[match.lowerBound..<(match.lowerBound + size)]
      let value = image.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(size)) }
      if value == checksum { return Data(image) }
      cursor = match.upperBound
    }
    return nil
  }

  // Snipaste packages app.ico as a qCompress record, once per Mach-O slice.
  // Use only the installed copy and keep the decompressed icon in memory.
  func snipasteIcon(at url: URL) -> Data? {
    binary(at: url, maxMiB: 64).flatMap(Self.embeddedIcon)
  }

  static func embeddedIcon(in data: Data) -> Data? {
    guard let name = "app.ico".data(using: .utf16BigEndian),
      let entry = data.range(of: name)
    else { return nil }
    let end = min(data.endIndex, entry.upperBound + 4 * 1024 * 1024)
    var cursor = entry.upperBound
    var attempts = 0
    // Qt stores two big-endian lengths before the zlib stream.
    while cursor < end, attempts < 16,
      let match = data.range(of: Data([0x78, 0x9c]), in: cursor..<end)
    {
      let pos = match.lowerBound
      cursor = match.upperBound
      guard pos - data.startIndex >= 8 else { continue }
      let packed = data.bigEndianInt(at: pos - 8) - 4
      let size = data.bigEndianInt(at: pos - 4)
      guard (8...524288).contains(packed), packed <= end - pos,
        (64...524288).contains(size)
      else { continue }
      attempts += 1
      var bytes = [UInt8](repeating: 0, count: size)
      var written = uLong(size)
      let status = data.withUnsafeBytes { raw in
        uncompress(
          &bytes, &written, raw.bindMemory(to: UInt8.self).baseAddress! + pos - data.startIndex,
          uLong(packed))
      }
      guard status == Z_OK, written == size, bytes.starts(with: [0, 0, 1, 0]),
        (1...16).contains(bytes[4]), bytes[5] == 0
      else { continue }
      return Data(bytes)
    }
    return nil
  }
}
