import Foundation

enum AppLanguage: String, CaseIterable {
  case system, simplified = "zh-Hans", english = "en"

  // Autonyms keep the picker usable even after choosing an unfamiliar language.
  @MainActor var title: String {
    switch self {
    case .system: localized("跟随系统")
    case .simplified: "简体中文"
    case .english: "English"
    }
  }

  func resolved(using preferences: [String] = Locale.preferredLanguages) -> Self {
    guard self == .system else { return self }
    for tag in preferences {
      switch Locale.Language(identifier: tag).languageCode?.identifier {
      case "zh": return .simplified
      case "en": return .english
      default: continue
      }
    }
    return .english
  }
}

@MainActor enum Localization {
  private static let key = "interfaceLanguage"
  private(set) static var selection = AppLanguage.system
  private(set) static var language = selection.resolved()
  private(set) static var locale = Locale(identifier: language.rawValue)
  private(set) static var bundle = resources(for: language)

  static func load(from defaults: UserDefaults) {
    selection = AppLanguage(rawValue: defaults.string(forKey: key) ?? "") ?? .system
    refresh()
  }

  static func select(_ choice: AppLanguage, in defaults: UserDefaults) {
    if choice == .system { defaults.removeObject(forKey: key) }
    else { defaults.set(choice.rawValue, forKey: key) }
    selection = choice
    refresh()
  }

  @discardableResult static func refresh() -> Bool {
    let next = selection.resolved()
    guard language != next else { return false }
    language = next
    locale = Locale(identifier: next.rawValue)
    bundle = resources(for: next)
    return true
  }

  // The packaged app and command-line builds each carry their own lproj folders.
  private static func resources(for language: AppLanguage) -> Bundle {
    let root = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    return Bundle(url: root.appending(path: language.rawValue + ".lproj", directoryHint: .isDirectory))
      ?? Bundle(url: root.appending(path: "en.lproj", directoryHint: .isDirectory)) ?? .main
  }
}

// LocalizationValue lets swiftc extract interpolations and their argument types.
@MainActor func localized(_ text: String.LocalizationValue) -> String {
  String(localized: text, bundle: Localization.bundle, locale: Localization.locale)
}
