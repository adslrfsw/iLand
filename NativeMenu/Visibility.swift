import AppKit

// A launcher owns exactly one way to hide originals. Both share the same
// selection, recovery marker, access checks and display lifecycle.
@MainActor enum MenuBackend {
  case system(any MenuHiding)
  case spacer(LegacyMenu)

  static var current: Self {
    if #available(macOS 27, *) { return .system(MenuPolicy()) }
    return .spacer(LegacyMenu())
  }

  var policy: (any MenuHiding)? {
    if case .system(let policy) = self { return policy }
    return nil
  }

  var spacer: LegacyMenu? {
    if case .spacer(let spacer) = self { return spacer }
    return nil
  }

  func release() {
    switch self {
    case .system(let policy): policy.release()
    case .spacer(let spacer): spacer.release()
    }
  }
}

@MainActor protocol MenuHiding {
  var available: Bool { get }
  var hidden: Set<String> { get }
  func supported(_ entry: Extra) -> Bool
  func apply(_ hidden: Set<String>) async -> Bool
  func release()
}

@MainActor final class MenuPolicy: MenuHiding {
  private final class Activation { var accepted: Bool? }
  private static let framework = dlopen(
    "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY)
  @MainActor private struct Interface {
    let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    let stop = NSSelectorFromString("invalidate")
    let configType: NSObject.Type
    let sessionType: NSObject.Type

    init?() {
      // A selector may survive an incompatible signature change. Only invoke
      // the arm64 method encodings verified on macOS 27.
      func matches(_ type: NSObject.Type, _ selector: Selector, _ signature: String) -> Bool {
        guard let method = class_getInstanceMethod(type, selector),
          let encoding = method_getTypeEncoding(method) else { return false }
        return String(cString: encoding) == signature
      }
      guard MenuPolicy.framework != nil,
        let config = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
        let session = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
        matches(config, configure, "@32@0:8@16@24"),
        matches(session, activate, "v32@0:8@16@?24"),
        matches(session, stop, "v16@0:8")
      else { return nil }
      configType = config
      sessionType = session
    }
  }
  private static let api = Interface()
  var available: Bool { Self.api != nil }

  // A hidden item cannot be hit-tested. Only reuse the same live AX element
  // while this session is actually hiding its bundle, never a saved shortcut.
  private var confirmed = [String: AXUIElement]()

  func supported(_ entry: Extra) -> Bool {
    guard available, !entry.hasKnownSiblings, let app = entry.app else { return false }
    let pid = app.processIdentifier
    let nodes = Extra.items(pid)
    let previous = hidden.contains(entry.bundle) ? confirmed[entry.bundle] : nil
    guard Self.restriction(entry.bundle, pid: pid, nodes: nodes, previous: previous) == nil else { return false }
    confirmed[entry.bundle] = nodes.onlyElement
    return true
  }

  nonisolated static func restriction(_ bundle: String, pid: pid_t, nodes: [AXUIElement],
                                     previous: AXUIElement? = nil) -> MenuStatus? {
    restriction(bundle, itemCount: nodes.count, layout: savedPositions) {
      guard let node = nodes.onlyElement else { return false }
      if let previous, CFEqual(previous, node) { return true }
      guard let agent = MenuBridge.menuBarAgent, let frame = MenuBridge.frame(node),
        MenuBridge.unfolded(MenuBridge.extras(agent.processIdentifier)),
        let hit = MenuBridge.hit(at: CGPoint(x: frame.midX, y: frame.midY), timeout: 0.1)
      else { return false }
      return hit.pid == pid && CFEqual(hit.node, node)
    }
  }

  nonisolated private static func savedPositions() throws -> [String: Any]? {
    let file = FileManager.default.homeDirectoryForCurrentUser.appending(
      path: "Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
    )
    let data = try Data(contentsOf: file)
    let preferences = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    return preferences?["TrailingItemPreferredPositions"] as? [String: Any]
  }

  // A folded sibling may be absent from AX. Only an explicit privacy denial
  // permits live verification instead of the saved layout. Corrupt data,
  // missing positions and multiple positions must never opt into that path.
  nonisolated static func restriction(_ bundle: String, itemCount: Int, layout: () throws -> [String: Any]?,
                                     verifyLive: () -> Bool) -> MenuStatus? {
    guard itemCount <= 1 else { return .multipleItems }
    let positions: [String: Any]
    do {
      guard let saved = try layout() else { return .unreadablePositions }
      positions = saved
    } catch CocoaError.fileReadNoPermission {
      return itemCount == 1 && verifyLive() ? nil : .unreadablePositions
    } catch { return .unreadablePositions }
    switch positions.keys.count(where: { $0.hasPrefix("status:" + bundle + "::") }) {
    case 0: return .missingPosition
    case 1: return nil
    default: return .multipleItems
    }
  }

  private(set) var hidden = Set<String>()
  private var allowedIDs: Set<String>?
  private var current: NSObject?
  private var pending: NSObject?
  func release() {
    if pending != nil || current != nil, let api = Self.api {
      _ = pending?.perform(api.stop)
      _ = current?.perform(api.stop)
    }
    pending = nil
    current = nil
    allowedIDs = nil
    hidden.removeAll()
    confirmed.removeAll()
  }
  func apply(_ hidden: Set<String>) async -> Bool {
    if hidden.isEmpty {
      release()
      return true
    }
    guard let api = Self.api, AXIsProcessTrusted() else { return false }
    let apps = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
    let allowed = Set(apps).subtracting(hidden)
    if allowedIDs == allowed {
      self.hidden = hidden
      return true
    }
    let system = (0...40).map { NSNumber(value: $0) }
    guard
      let raw = (api.configType as AnyObject).perform(NSSelectorFromString("alloc"))?
        .takeUnretainedValue(),
      let config = raw.perform(
        api.configure, with: system as NSArray, with: allowed.sorted() as NSArray)?.takeRetainedValue()
    else { return false }
    let session = api.sessionType.init()
    pending = session
    // Keep the existing configuration in force until its replacement is accepted.
    let result = Activation()
    let completion: @convention(block) (AnyObject?) -> Void = { error in
      let ok = error == nil
      Task { @MainActor in result.accepted = ok }
    }
    _ = session.perform(api.activate, with: config, with: completion)
    for _ in 0..<100 {
      if result.accepted != nil || pending !== session || Task.isCancelled { break }
      try? await Task.sleep(for: .milliseconds(15))
    }
    // A restore or permission change may have invalidated this session while awaiting IPC.
    guard pending === session else { return false }
    pending = nil
    guard result.accepted == true, AXIsProcessTrusted(), !Task.isCancelled else {
      _ = session.perform(api.stop)
      return false
    }
    let sources = confirmed.filter { hidden.contains($0.key) }
    release()
    confirmed = sources
    self.hidden = hidden
    allowedIDs = allowed
    current = session
    return true
  }
}

// Write before the first assertion. A leftover marker means the last session
// never released cleanly. A manual pause survives clean restarts as well.
@MainActor final class MenuSafety {
  enum Pause: Sendable {
    case manual, interrupted, unknownMarker, savePause, clearMarker, saveSelection, activation, layout

    @MainActor var title: String {
      switch self {
      case .manual: localized("已暂停隐藏")
      case .interrupted: localized("收纳已中断，按住 ⌘ 重新拖入以恢复")
      case .unknownMarker: localized("上次收纳意外中断，请在设置 → 菜单栏恢复收纳")
      case .savePause: localized("已暂停隐藏，但无法保存暂停状态")
      case .clearMarker: localized("无法清除恢复标记，已暂停隐藏")
      case .saveSelection: localized("已解除隐藏，但保存失败，请重试")
      case .activation: localized("收纳失败，已暂停隐藏")
      case .layout: localized("未能确认图标位置，已暂停隐藏")
      }
    }
  }

  private var marker: URL?
  private var armed = false
  private(set) var pauseReason: Pause?
  var reason: String? { pauseReason?.title }

  func load(beside store: URL) {
    let url = store.deletingLastPathComponent().appending(path: "menu-session")
    marker = url
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    switch try? String(contentsOf: url, encoding: .utf8) {
    case "paused": pauseReason = .manual
    case "active": pauseReason = .interrupted
    default: pauseReason = .unknownMarker
    }
  }

  func arm() -> Bool {
    guard reason == nil, let marker else { return false }
    if armed { return true }
    do {
      try Data("active".utf8).writeMenuFile(to: marker)
      armed = true
      return true
    } catch { return false }
  }

  func pause(_ cause: Pause = .manual) {
    pauseReason = cause
    armed = false
    guard let marker else { return }
    do { try Data("paused".utf8).writeMenuFile(to: marker) }
    catch { pauseReason = .savePause }
  }

  func resume() {
    if let marker, FileManager.default.fileExists(atPath: marker.path) {
      do { try FileManager.default.removeItem(at: marker) }
      catch {
        pauseReason = .clearMarker
        return
      }
    }
    armed = false
    pauseReason = nil
  }

  func disarm() {
    if armed { resume() }
  }
}

extension Launcher {
  var managedEntries: [Extra] {
    entries.filter { $0.managed == true && !recovery.isStarting($0.bundle) }
  }

  var managedPIDs: Set<pid_t> {
    Set(managedEntries.compactMap { $0.app?.processIdentifier })
  }

  var hidingIssue: String? {
    recovery.issue ?? safety.reason
  }

  func releaseMenu() {
    hiding.release()
    safety.disarm()
  }

  // Keep the recovery marker until the user's choice has been saved.
  private func interruptHiding() {
    recovery.cancelInteraction()
    hiding.release()
  }

  func setHidingPaused(_ paused: Bool) {
    if paused {
      interruptHiding()
      safety.pause()
      snapshots.schedule()
    } else {
      safety.resume()
      refreshPolicy()
    }
    layoutIcons()
    settings.refresh()
  }

  func restoreAllOriginals() {
    interruptHiding()
    var updated = entries
    for i in updated.indices { updated[i].managed = nil }
    if save(updated) { safety.disarm(); snapshots.schedule() }
    else { safety.pause(.saveSelection) }
    settings.refresh()
  }

  private var canApply: Bool {
    hidingIssue == nil && entries.contains { $0.managed == true }
  }

  private func applyMenu(_ hidden: Set<String>) async -> Bool {
    guard let policy = hiding.policy, canApply else { releaseMenu(); return false }
    if hidden.isEmpty { releaseMenu(); return true }
    let generation = recovery.generation
    let accepted = safety.arm() ? await policy.apply(hidden) : false
    // A cancelled click can interrupt a temporary reveal without invalidating
    // the whole display configuration. Its caller will restore the selection.
    guard generation == recovery.generation, !Task.isCancelled else { return false }
    if accepted {
      if canApply { return true }
      releaseMenu()
      return false
    }
    recovery.recheckEnvironment()
    if canApply && !needsPolicyRefresh {
      policy.release()
      safety.pause(.activation)
      settings.refresh()
      notify(localized("已暂停隐藏，请在设置中重试"))
    }
    return false
  }

  // For a new legacy drop, keep the item out of the collection until the
  // original has verifiably left the screen. Existing preferences survive failure.
  private func collectLegacy(_ entry: Extra, using legacy: LegacyMenu,
                             from origin: CGDirectDisplayID? = nil, retry: Bool = false) {
    if !retry, let issue = hidingIssue { notify(issue); return }
    guard !busy, !updatingPolicy else { notify(localized("正在整理菜单栏，请稍后再试")); return }
    guard !entry.hasKnownSiblings, let app = entry.app,
      Extra.items(app.processIdentifier).count == 1,
      !entries.contains(where: { $0.bundle == entry.bundle && !$0.sameItem(as: entry) })
    else { notify(localized("无法单独隐藏，已保留原图标")); return }
    if retry {
      resumeForDrop()
      if let issue = hidingIssue { notify(issue); return }
    }
    guard safety.arm() else { notify(localized("无法保存恢复标记，未添加入口")); return }
    let generation = recovery.generation
    beginInteraction(.legacy)
    updatingPolicy = true
    if !hint.isHidden { hint.stringValue = localized("正在整理菜单栏") }
    Task {
      defer {
        updatingPolicy = false
        layoutIcons()
        endInteraction(.legacy)
        if needsPolicyRefresh { refreshPolicy() }
      }
      guard recovery.generation == generation else { return }
      var updated = entries
      let index = updated.firstIndex { $0.sameItem(as: entry) } ?? updated.count
      if index == updated.count { updated.append(entry) }
      updated[index].managed = true
      let targets = updated.filter { $0.managed == true && !recovery.isStarting($0.bundle) && $0.app != nil }
      guard hidingIssue == nil else { releaseMenu(); return }
      let success = await legacy.apply(targets, from: origin)
      guard generation == recovery.generation else { return }
      guard success, legacy.active, !app.isTerminated,
        hidingIssue == nil else {
        releaseMenu()
        if safety.reason == nil {
          notify(localized("无法确认隐藏，已保留原图标"))
          needsPolicyRefresh = true
        }
        return
      }
      guard save(updated) else {
        releaseMenu()
        needsPolicyRefresh = true
        return
      }
    }
  }

  private func issueHiding(_ entry: Extra, excluding index: Int? = nil, retry: Bool = false) -> String? {
    if !retry, let hidingIssue { return hidingIssue }
    guard hiding.policy?.supported(entry) == true,
      !entries.indices.contains(where: { $0 != index && entries[$0].bundle == entry.bundle })
    else { return localized("无法单独隐藏，已保留原图标") }
    return nil
  }

  // Only a new, unambiguous drop can resume an interrupted session. Merely
  // restarting, regranting access or reconnecting a display must not hide items.
  var canRetryDrop: Bool {
    safety.pauseReason == .interrupted && recovery.block == nil
  }

  private func resumeForDrop() {
    safety.resume()
    layoutIcons()
    settings.refresh()
  }

  func completeDrop(_ entry: Extra?, from origin: CGDirectDisplayID? = nil) {
    guard let entry else { notify(localized("无法唯一识别该第三方图标")); return }
    let index = entries.firstIndex { $0.sameItem(as: entry) }
    let retry = canRetryDrop
    if let index, entries[index].managed == true, !retry {
      if let issue = hidingIssue { notify(issue); return }
      refreshPolicy()
      notify(localized("已在灵动岛中"))
      return
    }
    if let spacer = hiding.spacer {
      collectLegacy(index.map { entries[$0] } ?? entry, using: spacer, from: origin, retry: retry)
      return
    }
    if retry {
      guard !busy, !updatingPolicy else { notify(localized("正在整理菜单栏，请稍后再试")); return }
      if let issue = issueHiding(entry, excluding: index, retry: true) { notify(issue); return }
      resumeForDrop()
      if let issue = hidingIssue { notify(issue); return }
    }
    if let index, entries[index].managed == true {
      refreshPolicy()
    } else if let index {
      changeOriginal(index, remove: false, snapshot: entry.snapshotPNG)
    } else {
      // A system-policy shortcut remains useful when hiding is unavailable.
      let issue = issueHiding(entry)
      var added = entry
      added.managed = issue == nil ? true : nil
      guard save(entries + [added]) else { return }
      if let issue { notify(issue) } else { refreshPolicy() }
    }
  }

  func manage(_ entry: Extra, remove: Bool) {
    guard !busy, let index = entries.firstIndex(where: { $0.sameItem(as: entry) }) else { return }
    guard !remove, entries[index].managed != true, hiding.policy != nil,
      MenuSnapshot.eligible(entry), panel.screen != nil else {
      changeOriginal(index, remove: remove)
      return
    }
    let generation = recovery.generation
    beginInteraction(.snapshot)
    Task {
      let png = await snapshots.forCollection(entry, preferCached: false)
      endInteraction(.snapshot) {
        guard recovery.generation == generation, entries.indices.contains(index),
          entries[index].sameItem(as: entry), entries[index].managed != true else { return }
        changeOriginal(index, remove: false, snapshot: png)
      }
    }
  }

  func changeOriginal(_ index: Int, remove: Bool, snapshot: String? = nil) {
    let original = entries[index]
    let restore = original.managed == true
    if !restore && !remove {
      if let spacer = hiding.spacer { collectLegacy(original, using: spacer); return }
      if let issue = issueHiding(original, excluding: index) { notify(issue); return }
    }
    var updated = entries
    if remove { updated.remove(at: index) } else { updated[index].managed = restore ? nil : true }
    if !remove, let snapshot { updated[index].snapshotPNG = snapshot }
    if save(updated) {
      refreshPolicy()
      if restore || remove { snapshots.schedule() }
    }
  }

  // A relaunched app can be hidden before its first menu bar layout.
  // Temporarily allow just this bundle, then reapply the normal policy before pressing.
  func recoverMenuItem(_ entry: Extra) async -> Bool {
    guard let policy = hiding.policy, await MenuBridge.waitUntil({ !updatingPolicy }), canApply,
      managedEntries.contains(where: { $0.sameItem(as: entry) }),
      let app = entry.app, Extra.items(app.processIdentifier).isEmpty
    else { return false }
    var recovered = false
    updatingPolicy = true
    let other = managedEntries.filter {
      $0.bundle != entry.bundle && policy.supported($0)
    }
    if await applyMenu(Set(other.map(\.bundle))),
      await MenuBridge.waitUntil({ !Extra.items(app.processIdentifier).isEmpty }),
      entry.snapshotPNG == nil, !Task.isCancelled {
      recovered = await snapshots.forCollection(entry, preferCached: true) != nil
    }
    updatingPolicy = false
    refreshPolicy()
    _ = await MenuBridge.waitUntil { !updatingPolicy }
    return recovered
  }

  private func missingItem(_ entry: Extra) -> Bool {
    guard let app = entry.app else { return false }
    return Extra.items(app.processIdentifier).isEmpty
  }

  func stopLegacyHiding() {
    recovery.recheckEnvironment()
    guard canApply else { releaseMenu(); return }
    hiding.release()
    safety.pause(.layout)
    settings.refresh()
    notify(localized("已暂停隐藏，请在菜单栏设置中重试"))
  }

  func refreshPolicy(allowNewAppsOnly: Bool = false, warm: Bool = false) {
    guard canApply else { needsPolicyRefresh = false; releaseMenu(); return }
    if updatingPolicy || commandDrag.returning != nil
      || (hiding.spacer != nil && (busy || NSEvent.pressedMouseButtons != 0)) {
      needsPolicyRefresh = true
      return
    }
    updatingPolicy = true
    Task {
      defer { updatingPolicy = false }
      if warm, hiding.policy != nil, managedEntries.contains(where: MenuSnapshot.eligible) {
        let generation = recovery.generation
        await snapshots.refresh(settle: true)
        guard generation == recovery.generation || needsPolicyRefresh else { return }
      }
      // An unrelated app only needs a fresh allowlist. Do not query every
      // hidden app or expand the overflow arrow while the user is working.
      if allowNewAppsOnly, !needsPolicyRefresh, let policy = hiding.policy {
        _ = await applyMenu(policy.hidden)
        if !needsPolicyRefresh { return }
      }
      repeat {
        needsPolicyRefresh = false
        guard canApply else { releaseMenu(); break }
        let generation = recovery.generation
        switch hiding {
        case .spacer(let spacer):
          let selected = managedEntries.filter { $0.app != nil }
          if selected.isEmpty {
            releaseMenu()
          } else if !safety.arm() {
            stopLegacyHiding()
          } else if !(await spacer.apply(selected)), generation == recovery.generation,
            canApply, !needsPolicyRefresh {
            stopLegacyHiding()
          }
        case .system(let policy):
          let targets = managedEntries.filter { policy.supported($0) }
          let hidden = Set(targets.map(\.bundle))
          // Overflowed items have no AX handle until MenuBarAgent lays them out once.
          // Apply the restriction while the item still exists, then restore the arrow.
          var opened: MenuBridge.OpenedOverflow?
          if targets.contains(where: { missingItem($0) }), let bounds = panel.screen?.displayBounds,
            let (arrow, isOpen) = MenuBridge.arrow(bounds), !isOpen,
            let overflow = MenuBridge.OpenedOverflow(arrow, in: bounds)
          {
            opened = overflow
            _ = await MenuBridge.waitUntil {
              generation != recovery.generation || needsPolicyRefresh || !targets.contains { missingItem($0) }
            }
          }
          if !needsPolicyRefresh, generation == recovery.generation { _ = await applyMenu(hidden) }
          opened?.close()
        }
      } while needsPolicyRefresh
    }
  }
}
