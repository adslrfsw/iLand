import AppKit

@MainActor func checkLanguages(_ prefs: UserDefaults) throws {
  Localization.load(from: prefs)
  precondition(Localization.selection == .system)
  precondition(AppLanguage.allCases == [.system, .simplified, .english])
  for tag in ["zh-CN", "zh-SG", "zh-HK", "zh-TW", "zh-Hant", "zh-Hans"] {
    precondition(AppLanguage.system.resolved(using: [tag, "en-US"]) == .simplified, tag)
  }
  precondition(AppLanguage.system.resolved(using: ["en-GB", "zh-CN"]) == .english)
  precondition(AppLanguage.system.resolved(using: ["it-IT", "zh-CN"]) == .simplified)
  precondition(AppLanguage.system.resolved(using: ["it-IT"]) == .english)
  precondition(AppLanguage.simplified.resolved(using: ["en-US"]) == .simplified)
  precondition(AppLanguage.english.resolved(using: ["zh-CN"]) == .english)
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  precondition(AppIdentity.name == "iLand Community")
  precondition(AppIdentity.preferences == "io.github.adslrfsw.iland.community")
  precondition(owner.store == URL.applicationSupportDirectory.appending(path: "iLand Community/items.json"))
  precondition(AppLanguage.allCases.dropFirst().map(\.title) == ["简体中文", "English"])
  try checkLiveLanguages(owner, titles: ["zh-Hans": "通用", "en": "General"])
  precondition(Kitten.bundled[0].id == "seafoam" && Kitten.bundled[0].title == "Seafoam")
  precondition(owner.header.settingsButton.toolTip == "Settings" && Target.network.displayName == "Network Speed")
  precondition(owner.player.subviews.contains { $0.toolTip == "Play" })
  let saved = UserDefaults(suiteName: UUID().uuidString)!
  saved.set("it", forKey: "interfaceLanguage")
  Localization.load(from: saved)
  precondition(Localization.selection == .system && Localization.language == AppLanguage.system.resolved())
  saved.removeObject(forKey: "interfaceLanguage")
  Localization.load(from: prefs)
  precondition(Localization.selection == .english)
  owner.selectLanguage(.system)
  Localization.load(from: prefs)
  precondition(Localization.selection == .system && Localization.language == AppLanguage.system.resolved())
  print("PASS: system language matching, live Chinese and English switching, saved choice, media and third-party names")
}

@MainActor func checkLiveLanguages(_ owner: Launcher, titles: [String: String]) throws {
  precondition(Set(AppLanguage.allCases.dropFirst().map(\.rawValue)) == Set(titles.keys))
  let track = try JSONDecoder().decode(Track.self, from: Data(#"{"title":"歌名 100%","artist":"Artist","playing":false}"#.utf8))
  owner.player.display(track)
  let item = Extra(bundle: "example", name: "外部 App", key: "AXTitle", value: "100% %@", builtin: nil)
  for language in AppLanguage.allCases where language != .system {
    owner.selectLanguage(language)
    precondition(Localization.language == language && SettingsTab.general.label.title == titles[language.rawValue])
    precondition(Localization.bundle.bundleURL.lastPathComponent == language.rawValue + ".lproj")
    precondition(owner.header.settingsButton.toolTip == localized("设置"))
    precondition(owner.header.pinButton.toolTip == localized("固定展开"))
    precondition(item.label == "外部 App · 100% %@" && localized("移除\(item.label)").contains(item.label))
    let percent = 37
    let volume = localized("系统音量 \(percent)%")
    precondition(volume.contains("37") && volume.filter { $0 == "%" }.count == 1)
    let report = MenuDiagnostics(legacy: false, trusted: true, screens: 2, block: nil, pause: nil,
                                 rows: [.init(managed: true, status: .accepted)]).report
    precondition(report.contains("2") && report.contains(localized("已授权")) && report.contains(MenuStatus.accepted.title))
    precondition(owner.player.track?.title == track.title && owner.player.track?.artist == track.artist)
  }
  owner.selectLanguage(.english)
}
