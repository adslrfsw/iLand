import Foundation

// Each case is its own accessory app. Only the pair shares one PID and bundle ID.
enum Sample: String, CaseIterable, Sendable {
  case menu, popover, meter, pair

  var bundleID: String { "io.github.adslrfsw.iland.community.menulab." + rawValue }
  var title: String {
    switch self {
    case .menu: "标准菜单"
    case .popover: "自定义弹窗"
    case .meter: "动态文字"
    case .pair: "双图标"
    }
  }

  var entries: [String] { self == .pair ? ["A", "B"] : [title] }
  static let readings = [9, 42, 100, 78, 16]
}

// Only source-side evidence crosses the pipe. A created item can still be hidden by macOS.
enum SampleEvent: Codable, Sendable {
  case created
  case removed
  case reading(Int)
  case info(String)
  case action(String)
}
