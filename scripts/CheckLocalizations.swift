import Foundation

private struct Catalog: Decodable {
  struct Unit: Decodable { let state, value: String }
  struct Translation: Decodable { let stringUnit: Unit? }
  struct Entry: Decodable { let localizations: [String: Translation]? }
  let sourceLanguage: String
  let strings: [String: Entry]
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
    let catalog = try decoder.decode(Catalog.self, from: Data(contentsOf: URL(filePath: args[1])))
    let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: args[2]), includingPropertiesForKeys: nil)
    var sources = Set<String>()
    for file in files where file.pathExtension == "stringsdata" {
      let extraction = try decoder.decode(Extraction.self, from: Data(contentsOf: file))
      sources.formUnion((extraction.tables["Localizable"] ?? []).map(\.key))
    }

    let source = AppLanguage.simplified.rawValue
    let english = AppLanguage.english.rawValue
    guard catalog.sourceLanguage == source, !sources.isEmpty else {
      print("请检查源语言和 Swift 文案提取结果")
      exit(1)
    }
    var valid = true
    for key in Set(catalog.strings.keys).subtracting(sources).sorted() {
      print("原文已移除，请核对旧译文  \(key)")
      valid = false
    }
    for key in sources.sorted() {
      guard let translations = catalog.strings[key]?.localizations, translations.count == 1,
            let unit = translations[english]?.stringUnit, unit.state == "translated",
            !unit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let tokens = placeholders(key), placeholders(unit.value) == tokens else {
        print("请仅保留完整的英文译文，并核对占位符  \(key)")
        valid = false
        continue
      }
    }
    guard valid else { exit(1) }
    print("本地化检查通过 · \(sources.count) 条文案 · 简体中文和英文")

    // xcstringstool omits the source language when keys are their own values.
    // Provide an explicit bundle so a manual switch to Chinese always works.
    if !args[3].isEmpty {
      let directory = URL(filePath: args[3]).appending(path: source + ".lproj")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let strings = Dictionary(uniqueKeysWithValues: sources.map { ($0, $0) })
      let data = try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
      try data.write(to: directory.appending(path: "Localizable.strings"))
    }
  }
}
