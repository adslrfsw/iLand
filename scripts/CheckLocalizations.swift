import Foundation

private struct Catalog: Codable {
  struct Unit: Codable { let state, value: String }
  struct Translation: Codable { let stringUnit: Unit? }
  struct Entry: Codable { var localizations: [String: Translation]? }
  let sourceLanguage, version: String
  var strings: [String: Entry]
}

private struct Extraction: Decodable {
  struct Entry: Decodable { let key: String }
  let tables: [String: [Entry]]
}

@main
struct CheckLocalizations {
  // Keep the argument types and order emitted by Swift, including literal %.
  private static func placeholders(_ text: String) -> [Substring]? {
    let tokens = text.matches(of: /%(?:@|lld|%|.)?/).map(\.output)
    return tokens.allSatisfy { ["%@", "%lld", "%%"].contains($0) } ? tokens : nil
  }

  static func main() throws {
    let args = CommandLine.arguments
    let decoder = JSONDecoder()
    let resources = URL(filePath: args[1], directoryHint: .isDirectory)
    let info = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: resources.appending(path: "Info.plist")), format: nil) as? [String: Any]
    let codes = AppLanguage.supported(in: info).map(\.rawValue)
    let languages = Set(codes)
    var catalog = try decoder.decode(Catalog.self, from: Data(contentsOf: resources.appending(path: "Localizable.xcstrings")))
    let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: args[2]), includingPropertiesForKeys: nil)
    var sources = Set<String>()
    for file in files where file.pathExtension == "stringsdata" {
      let extraction = try decoder.decode(Extraction.self, from: Data(contentsOf: file))
      sources.formUnion((extraction.tables["Localizable"] ?? []).map(\.key))
    }

    let source = AppLanguage.simplified.rawValue
    let english = AppLanguage.english.rawValue
    guard catalog.sourceLanguage == source, !sources.isEmpty, languages.count == codes.count,
          languages.isSuperset(of: [source, english]), !languages.contains("system") else {
      print("请检查源语言和 Swift 文案提取结果")
      exit(1)
    }
    // A distribution supplies its own artwork names and additional translations.
    // Keep the English text of shared UI strings in one place.
    if args[1] != "NativeMenu" {
      let base = try decoder.decode(Catalog.self, from: Data(contentsOf: URL(filePath: "NativeMenu/Localizable.xcstrings")))
      for (key, entry) in base.strings where catalog.strings[key] != nil {
        catalog.strings[key]?.localizations?[english] = entry.localizations?[english]
      }
    }
    let expected = languages.subtracting([source])
    var valid = true
    for key in Set(catalog.strings.keys).subtracting(sources).sorted() {
      print("原文已移除，请核对旧译文  \(key)")
      valid = false
    }
    for key in sources.sorted() {
      let translations = catalog.strings[key]?.localizations ?? [:]
      let invalid = expected.filter { code in
        guard let unit = translations[code]?.stringUnit, unit.state == "translated",
              !unit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let tokens = placeholders(key), placeholders(unit.value) == tokens else { return true }
        return false
      }.union(Set(translations.keys).subtracting(expected))
      if !invalid.isEmpty {
        print("请核对译文、语言和占位符 [\(invalid.sorted().joined(separator: ", "))]  \(key)")
        valid = false
      }
    }
    guard valid else { exit(1) }
    print("本地化检查通过 · \(sources.count) 条文案 · \(codes.joined(separator: ", "))")

    // xcstringstool omits the source language when keys are their own values.
    // Provide an explicit bundle so a manual switch to Chinese always works.
    if !args[3].isEmpty {
      try JSONEncoder().encode(catalog).write(to: URL(filePath: args[4]))
      let directory = URL(filePath: args[3]).appending(path: source + ".lproj")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let strings = Dictionary(uniqueKeysWithValues: sources.map { ($0, $0) })
      let data = try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
      try data.write(to: directory.appending(path: "Localizable.strings"))
    }
  }
}
