import AppKit

// MediaRemote can keep the same elapsed-time anchor for an entire video.
// Read only the visible player's time controls, off the main thread.
actor DouyinClock {
  struct Reading: Sendable {
    let elapsed: Double
    let duration: Double
    let sampledAt = Date()

    // In the background the text can stay unchanged for several seconds.
    func position(at date: Date, rate: Double) -> Double {
      let seconds = max(0, date.timeIntervalSince(sampledAt)) * rate
      return min(duration, max(0, elapsed + seconds))
    }

    init?(current: String, total: String, duration: Double) {
      guard let elapsed = Self.seconds(current), let end = Self.seconds(total),
            end > 0, elapsed <= end, abs(end - duration) < 1 else { return nil }
      self.elapsed = elapsed
      self.duration = end
    }

    private static func seconds(_ text: String) -> Double? {
      let fields = text.split(separator: ":", omittingEmptySubsequences: false)
      guard (2...3).contains(fields.count) else { return nil }
      var seconds = 0
      for (index, part) in fields.enumerated() {
        guard part.utf8.count <= 4, part.allSatisfy(\.isNumber), let value = Int(part),
              index == 0 || (part.count == 2 && value < 60) else { return nil }
        seconds = seconds * 60 + value
      }
      return Double(seconds)
    }
  }

  typealias Reader = @Sendable () async -> Reading?
  private let bundle: String
  private let duration: Double
  private var controls: (current: AXUIElement, total: AXUIElement)?

  static func reader(bundle: String, duration: Double) -> Reader {
    let clock = DouyinClock(bundle: bundle, duration: duration)
    return { await clock.read() }
  }

  private init(bundle: String, duration: Double) {
    self.bundle = bundle
    self.duration = duration
  }

  private func read() -> Reading? {
    if let controls, let reading = sample(controls.current, controls.total) { return reading }
    controls = nil
    guard AXIsProcessTrusted(), !Task.isCancelled,
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.1)
    guard let window = MenuBridge.element(root, "AXMainWindow") else { return nil }
    // Stop at the Electron web area. Never walk the feed or depend on child indices.
    var queue = [window]
    for index in 0..<32 {
      guard index < queue.count, !Task.isCancelled else { break }
      let node = queue[index]
      if MenuBridge.attr(node, "AXRole") as? String == "AXWebArea" {
        if let reading = findClock(in: node) { return reading }
      } else {
        queue.append(contentsOf: MenuBridge.children(node).prefix(32 - queue.count))
      }
    }
    return nil
  }

  private func findClock(in web: AXUIElement) -> Reading? {
    let search: [String: Any] = [
      "AXSearchKey": "AXStaticTextSearchKey", "AXSearchText": "/", "AXDirection": "AXDirectionNext",
      "AXVisibleOnly": true, "AXResultsLimit": 32,
    ]
    var result: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(web, "AXUIElementsForSearchPredicate" as CFString,
      search as CFDictionary, &result) == .success, let matches = result as? [AXUIElement] else { return nil }
    for match in matches {
      guard !Task.isCancelled else { return nil }
      guard let separator = MenuBridge.element(match, "AXParent"), hasClass(separator, "time-separator"),
            let clock = MenuBridge.element(separator, "AXParent"), hasClass(clock, "xgplayer-time") else { continue }
      let fields = MenuBridge.children(clock)
      guard let current = fields.first(where: { hasClass($0, "time-current") }),
            let total = fields.first(where: { hasClass($0, "time-duration") }),
            let reading = sample(current, total) else { continue }
      controls = (current, total)
      return reading
    }
    return nil
  }

  // The static text nodes are replaced during playback. Their parents are stable.
  private func sample(_ current: AXUIElement, _ total: AXUIElement) -> Reading? {
    func text(_ group: AXUIElement) -> String? {
      guard let label = MenuBridge.children(group).first else { return nil }
      return MenuBridge.attr(label, "AXValue") as? String
    }
    guard let position = text(current), let end = text(total) else { return nil }
    return Reading(current: position, total: end, duration: duration)
  }

  private func hasClass(_ node: AXUIElement, _ name: String) -> Bool {
    (MenuBridge.attr(node, "AXDOMClassList") as? [String])?.contains(name) == true
  }
}
