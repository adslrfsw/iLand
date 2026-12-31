import AppKit

@MainActor func withTestLauncher(defaults: UserDefaults = .iLand,
                                 _ check: @MainActor (Launcher, RecordingPolicy) async throws -> Void) async rethrows {
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  let policy = RecordingPolicy()
  let owner = Launcher(defaults: defaults, hiding: .system(policy))
  defer {
    owner.recovery.stop()
    try? FileManager.default.removeItem(at: directory)
  }
  owner.store = directory.appending(path: "items.json")
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  try await check(owner, policy)
}

// Exercise Launcher and MenuRecovery without ever restricting the host menu bar.
@MainActor final class RecordingPolicy: MenuHiding {
  let available = true
  var supports: (Extra) -> Bool = { _ in true }
  var holdNext = false
  var pending: CheckedContinuation<Bool, Never>?
  private(set) var requests = [Set<String>]()
  private(set) var hidden = Set<String>()

  func supported(_ entry: Extra) -> Bool { supports(entry) }
  func release() { hidden = [] }
  func apply(_ bundles: Set<String>) async -> Bool {
    requests.append(bundles)
    if holdNext {
      holdNext = false
      return await withCheckedContinuation { pending = $0 }
    }
    hidden = bundles
    return true
  }

  func rejectInterruptedRequest() {
    pending!.resume(returning: false)
    pending = nil
  }
}
