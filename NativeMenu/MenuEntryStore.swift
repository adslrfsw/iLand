import Foundation

extension Data {
  func writeMenuFile(to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try write(to: url, options: .atomic)
  }
}

// The original file is an ordered JSON array, including offline entries.
// Never turn a failed read into a writable empty collection.
struct MenuEntryStore {
  private enum Failure: Error { case reloadRequired }

  private(set) var entries = [Extra]()
  private(set) var blocked = false
  private var snapshot: Data?

  private func read(_ file: URL) throws -> Data? {
    do { return try Data(contentsOf: file) }
    catch CocoaError.fileReadNoSuchFile { return nil }
  }

  mutating func load(from file: URL) {
    do {
      let data = try read(file)
      entries = try data.map { try JSONDecoder().decode([Extra].self, from: $0) } ?? []
      snapshot = data
      blocked = false
    } catch {
      blocked = true
    }
  }

  // Compare with the last successful read or write, including a first launch
  // with no file. A restored file must be reloaded before edits can resume.
  mutating func save(_ updated: [Extra], to file: URL) throws {
    guard !blocked, try read(file) == snapshot else {
      blocked = true
      throw Failure.reloadRequired
    }
    let data = try JSONEncoder().encode(updated)
    try data.writeMenuFile(to: file)
    entries = updated
    snapshot = data
  }
}

extension Launcher {
  var entries: [Extra] { collection.entries }

  func loadEntries() { collection.load(from: store) }

  @discardableResult func save(_ updated: [Extra]) -> Bool {
    let added = updated.count > entries.count
    do {
      try collection.save(updated, to: store)
    } catch {
      if collection.blocked {
        releaseMenu()
        settings.refresh()
        notify(MenuRecovery.Block.records.title)
      } else {
        notify(localized("无法保存入口"))
      }
      return false
    }
    rebuild()
    if added { guide?.didCollect() }
    return true
  }
}
