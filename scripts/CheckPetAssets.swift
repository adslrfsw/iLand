import Foundation

@main
struct CheckPetAssets {
  static func main() {
    do {
      let skins = try Kitten.load(from: URL(filePath: "NativeMenu/Assets/Kitten"))
      // Let swiftc extract these dynamic names alongside literal UI strings.
      print("import Foundation")
      print("private let petTitles: [String.LocalizationValue] = \(skins.map(\.titleKey))")
    } catch {
      FileHandle.standardError.write(Data("宠物素材校验失败 \(error)\n".utf8))
      exit(1)
    }
  }
}
