import Foundation

extension UserDefaults {
  // Keep command-line and packaged builds in the same community-only suite.
  @MainActor static let iLand = UserDefaults(suiteName: "io.github.adslrfsw.iland.community")!
}
