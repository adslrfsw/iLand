import AppKit

// Only selected entries get disk storage. The rest of the visible bar is
// prepared in memory so a drag never has to sample the pixels under it.
@MainActor final class MenuSnapshotCache {
  private weak var owner: Launcher?
  private var pictures = [MenuSnapshot.Picture]()
  private var display: CGDirectDisplayID?
  private var scheduled: Task<Void, Error>?
  private var reading: Task<Void, Never>?
  private var revision = 0
  private var access = false

  init(_ owner: Launcher) { self.owner = owner }

  func cancel(clear: Bool = false) {
    revision &+= 1
    scheduled?.cancel()
    scheduled = nil
    reading?.cancel()
    if clear { pictures.removeAll() }
  }

  func checkAccess() {
    guard #available(macOS 27, *), let owner, owner.hiding.policy != nil else { return }
    let granted = owner.recovery.trusted && CGPreflightScreenCaptureAccess()
    guard granted != access else { return }
    access = granted
    if granted { schedule() } else { cancel(clear: true) }
  }

  func schedule(after delay: Duration = .milliseconds(450)) {
    guard access else { return }
    scheduled?.cancel()
    scheduled = Task { [weak self] in
      try await Task.sleep(for: delay)
      guard let self, let owner else { return }
      for _ in 0..<3 where owner.busy || owner.updatingPolicy || NSEvent.pressedMouseButtons != 0 {
        try await Task.sleep(for: .milliseconds(250))
      }
      if !owner.updatingPolicy { await refresh() }
    }
  }

  func cached(_ entry: Extra) -> String? {
    guard let owner, let display, display == owner.panel.screen?.displayID,
      let hit = pictures.first(where: { $0.entry.sameItem(as: entry) }),
      !hit.source.isTerminated, entry.app == hit.source else { return nil }
    return hit.png
  }

  // The drop has finished, or the original is visible during a settings
  // change or recovery. Give a cold cache a bounded window before hiding.
  func forCollection(_ entry: Extra, preferCached: Bool) async -> String? {
    guard #available(macOS 27, *), MenuSnapshot.eligible(entry), let source = entry.app,
      CGPreflightScreenCaptureAccess() else { return nil }
    if preferCached, let png = cached(entry) { return png }
    for _ in 0..<5 where reading?.isCancelled == true {
      do { try await Task.sleep(for: .milliseconds(20)) } catch { return nil }
    }
    _ = await capture(settle: true, required: entry)
    guard !source.isTerminated, entry.app == source else { return nil }
    return cached(entry)
  }

  // Opportunistic refresh never reveals a hidden application or replaces
  // a known image on failure. Check the current selection after suspension.
  func refresh(settle: Bool = false) async {
    guard let owner, access, !owner.busy else { return }
    if settle { scheduled?.cancel(); scheduled = nil }
    let fresh = await capture(settle: settle)
    store(fresh)
  }

  // A click can briefly reveal a missing item for AX recovery. Only update
  // its button after the click has released its original index and anchor.
  func storeRecovered(_ entry: Extra) {
    store(pictures.filter { $0.entry.sameItem(as: entry) })
  }

  private func store(_ fresh: [MenuSnapshot.Picture]) {
    guard let owner, !fresh.isEmpty, !owner.busy, !owner.collection.blocked else { return }
    var updated = owner.entries
    var changed = false
    for i in updated.indices {
      guard let match = fresh.first(where: { $0.entry.sameItem(as: updated[i]) }),
        !match.source.isTerminated, match.png != updated[i].snapshotPNG else { continue }
      updated[i].snapshotPNG = match.png
      changed = true
    }
    if changed { owner.save(updated) }
  }

  private func capture(settle: Bool, required: Extra? = nil) async -> [MenuSnapshot.Picture] {
    guard #available(macOS 27, *), let owner, owner.hiding.policy != nil, let screen = owner.panel.screen,
      let id = screen.displayID, reading == nil, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()
    else { return [] }
    let token = revision
    func valid() -> Bool {
      !Task.isCancelled && revision == token && owner.panel.screen?.displayID == id
        && (required != nil || !owner.busy) && !owner.commandDrag.dragging && NSEvent.pressedMouseButtons == 0
    }
    guard settle || valid() else { return [] }
    // Bound the caller even when the window server stalls. Keep one outstanding
    // request until the underlying call returns, including after cancellation.
    let (stream, continuation) = AsyncStream<[MenuSnapshot.Picture]>.makeStream()
    let task = Task {
      defer { reading = nil; continuation.finish() }
      if settle { try? await Task.sleep(for: .milliseconds(300)) }
      for attempt in 0..<2 {
        if attempt > 0 { try? await Task.sleep(for: .milliseconds(140)) }
        guard valid() else { return }
        let batch = await MenuSnapshot.read(on: screen, valid: valid)
        if let required, attempt == 0, !batch.contains(where: { $0.entry.sameItem(as: required) }) { continue }
        if !batch.isEmpty { continuation.yield(batch); return }
      }
    }
    reading = task
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(1050))
      continuation.finish()
    }
    defer { task.cancel(); timeout.cancel() }
    for await batch in stream {
      guard valid(), AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { return [] }
      if display != id { pictures.removeAll(); display = id }
      pictures.removeAll { old in
        old.source.isTerminated || batch.contains(where: { $0.entry.sameItem(as: old.entry) })
      }
      pictures.append(contentsOf: batch)
      return batch
    }
    return []
  }
}
