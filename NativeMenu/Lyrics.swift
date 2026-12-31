import Foundation

struct Lyrics: Sendable {
  private var lines: [(time: Double, text: String)] = []
  var isEmpty: Bool { lines.isEmpty }
  private var offset = 0.0

  init(_ source: String = "") {
    for line in source.split(whereSeparator: \.isNewline) {
      var rest = line[...]
      var times = [Double]()
      while rest.first == "[", let end = rest.firstIndex(of: "]") {
        let tag = rest[rest.index(after: rest.startIndex)..<end]
        let parts = tag.split(separator: ":")
        guard parts.count == 2 else { break }
        if parts[0] == "offset", let ms = Double(parts[1]), ms.isFinite {
          offset = ms / 1000
        } else if let m = Int(parts[0]), m >= 0, let s = Double(parts[1]), (0..<60).contains(s) {
          times.append(Double(m) * 60 + s)
        } else { break }
        rest = rest[rest.index(after: end)...]
      }
      let text = rest.trimmingCharacters(in: .whitespaces)
      for time in times { lines.append((time, text)) }
    }
    lines.sort { $0.time < $1.time }
  }

  func line(at seconds: Double, advance: Double) -> String? {
    let position = seconds + advance + offset
    var low = 0, high = lines.count
    while low < high {
      let mid = (low + high) / 2
      if lines[mid].time <= position { low = mid + 1 } else { high = mid }
    }
    return low == 0 ? nil : lines[low - 1].text
  }

  static func load(folder: URL, title: String, artist: String?) -> Lyrics {
    var names = [title]
    if let artist, !artist.isEmpty { names.insert(artist + " - " + title, at: 0) }
    for name in names {
      let file = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_") + ".lrc")
      guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
        info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 1_048_576,
        let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
      return Lyrics(text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")))
    }
    return Lyrics()
  }
}
