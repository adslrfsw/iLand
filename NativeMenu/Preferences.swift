import Foundation

// Distribution builds can keep their original preferences and menu records.
// Command-line tools and a plain checkout use the community defaults.
enum AppIdentity {
  static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "iLand Community"
  static let preferences = Bundle.main.object(forInfoDictionaryKey: "iLandPreferencesSuite") as? String
    ?? "io.github.adslrfsw.iland.community"
  static let folder = Bundle.main.object(forInfoDictionaryKey: "iLandSupportFolder") as? String
    ?? "iLand Community"
}

extension UserDefaults {
  // Foundation rejects the app's own bundle ID as an additional suite.
  @MainActor static let iLand: UserDefaults = Bundle.main.bundleIdentifier == AppIdentity.preferences
    ? .standard : UserDefaults(suiteName: AppIdentity.preferences)!
}
