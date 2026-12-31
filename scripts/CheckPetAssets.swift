import Foundation

@main
struct CheckPetAssets {
  static func main() {
    do {
      let skins = try Kitten.load(from: URL(filePath: CommandLine.arguments[1]))
      // Let swiftc extract these dynamic names alongside literal UI strings.
      print("import Foundation")
      let titles = skins.map(\.titleKey) + CommandLine.arguments.dropFirst(2)
      print("private let resourceTitles: [String.LocalizationValue] = \(titles)")
    } catch {
      FileHandle.standardError.write(Data("宠物素材校验失败 \(error)\n".utf8))
      exit(1)
    }
  }
}
