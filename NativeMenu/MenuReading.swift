import AppKit

// Only display short, unambiguous values. A status item's title can also be
// a document name, a tooltip or a menu command. Never persist the AX text.
enum MenuReading {
  static func number(_ raw: String) -> String? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard text.utf8.count <= 8, text.wholeMatch(of: #/[0-9]{1,7}\+?/#) != nil else { return nil }
    return text
  }

  static func value(title: String?, dock: String? = nil) -> String? {
    let text = title?.trimmingCharacters(in: .whitespaces) ?? ""
    if let count = number(text.isEmpty ? dock ?? "" : text) {
      return count == "0" ? nil : count
    }
    guard text.utf8.count <= 24,
      text.wholeMatch(of: #/[↑↓]?\h*[0-9]{1,6}(?:[.,][0-9]{1,2})?\h*(?:%|°[CF]|[kKMGT]?i?[Bb](?:\/s|ps))/#) != nil
    else { return nil }
    return text
  }

  // A helper's menu item may belong to the enclosing application in the Dock.
  static func applicationPath(_ url: URL) -> String {
    let parts = url.standardizedFileURL.pathComponents
    guard let app = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return url.path }
    return NSString.path(withComponents: Array(parts[...app]))
  }

  private static func badges(for paths: Set<String>) -> [String: String] {
    guard !paths.isEmpty,
      let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").onlyElement
    else { return [:] }
    let root = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.1)
    var result = [String: String]()
    for list in MenuBridge.children(root) where MenuBridge.attr(list, "AXRole") as? String == "AXList" {
      for item in MenuBridge.children(list) {
        if Task.isCancelled { return [:] }
        guard MenuBridge.attr(item, "AXSubrole") as? String == "AXApplicationDockItem",
          let url = MenuBridge.attr(item, "AXURL") as? URL, url.isFileURL,
          paths.contains(url.standardizedFileURL.path),
          let label = MenuBridge.attr(item, "AXStatusLabel") as? String, let count = number(label)
        else { continue }
        result[url.standardizedFileURL.path] = count
      }
    }
    return result
  }

  // One Dock traversal per refresh, off the UI thread. A hidden AX item may
  // have no frame, or a stale one. Use its identity, never its location.
  static func read(_ entries: [Extra]) async -> [String?] {
    var values = Array<String?>(repeating: nil, count: entries.count)
    var paths = [Int: String]()
    guard AXIsProcessTrusted() else { return values }
    for (index, entry) in entries.enumerated() {
      if Task.isCancelled { return values }
      guard let app = entry.app else { continue }
      let nodes = Extra.items(app.processIdentifier)
      let node = entry.matching(nodes)
      let title = node.flatMap { MenuBridge.attr($0, "AXTitle") as? String }
      values[index] = value(title: title)
      if !entry.hasKnownSiblings, nodes.count <= 1,
        (title ?? "").trimmingCharacters(in: .whitespaces).isEmpty, let url = app.bundleURL {
        paths[index] = applicationPath(url)
      }
    }
    let labels = badges(for: Set(paths.values))
    for (i, path) in paths { values[i] = value(title: nil, dock: labels[path]) }
    return values
  }
}
