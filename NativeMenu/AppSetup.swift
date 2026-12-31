import AppKit
import ServiceManagement

@MainActor enum AppSetup {
  static let isPackaged = Bundle.main.bundleURL.pathExtension == "app"

  static func openAccessibilitySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  static var loginState: NSControl.StateValue {
    switch SMAppService.mainApp.status {
    case .enabled: .on
    case .requiresApproval: .mixed
    default: .off
    }
  }
}

extension Launcher {
  func showGuide(from step: GuideStep = .welcome) {
    settings.close()
    if guide == nil { guide = FirstRunGuide(self) }
    guide?.show(from: step)
  }

  @objc func toggleLogin() {
    let service = SMAppService.mainApp
    do {
      switch service.status {
      case .enabled: try service.unregister()
      case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
      default:
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      }
    } catch {
      let alert = NSAlert(error: error)
      alert.messageText = localized("无法更改登录项，请确认 iLand 已安装到「应用程序」")
      alert.runModal()
    }
  }
}
