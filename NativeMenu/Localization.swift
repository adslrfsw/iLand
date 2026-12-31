import Foundation

struct AppLanguage: Hashable, CaseIterable {
  let rawValue: String
  private init(_ code: String) { rawValue = code }

  static let system = Self("system")
  static let simplified = Self("zh-Hans")
  static let english = Self("en")
  static let allCases = [system] + supported(in: Bundle.main.infoDictionary)

  static func supported(in info: [String: Any]?) -> [Self] {
    guard let codes = info?["CFBundleLocalizations"] as? [String] else { return [.simplified, .english] }
    return codes.map(Self.init)
  }

  // Autonyms keep the picker usable even after choosing an unfamiliar language.
  @MainActor var title: String {
    if self == .system { return localized("跟随系统") }
    let locale = Locale(identifier: rawValue)
    return locale.localizedString(forIdentifier: rawValue)?.capitalized(with: locale) ?? rawValue
  }

  func resolved(using preferences: [String] = Locale.preferredLanguages) -> Self {
    guard self == .system else { return self }
    for tag in preferences {
      let language = Locale.Language(identifier: tag)
      guard let code = language.languageCode?.identifier else { continue }
      if let script = language.script?.identifier,
         let match = Self.allCases.first(where: { $0.rawValue == "\(code)-\(script)" }) {
        return match
      }
      if code == "zh" { return .simplified }
      if let match = Self.allCases.first(where: { $0.rawValue == code && $0 != .system }) { return match }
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
    let saved = defaults.string(forKey: key)
    selection = AppLanguage.allCases.first { $0.rawValue == saved } ?? .system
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
