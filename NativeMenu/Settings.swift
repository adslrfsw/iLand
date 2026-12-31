import AppKit
import Combine
import SwiftUI

private final class SettingsWindow: NSWindow {
  var requestQuit: (() -> Void)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      switch event.charactersIgnoringModifiers {
      case "w": performClose(nil)
      case "q": if !event.isARepeat { requestQuit?() }
      default: return super.performKeyEquivalent(with: event)
      }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

extension Launcher {
  @objc func showSettings() {
    guard !busy else { return }
    if !pinned { expand(false) }
    settings.show(tab: updates.reminder == nil ? nil : .about)
  }
}

@MainActor final class IslandSettings: NSObject, ObservableObject, NSWindowDelegate {
  unowned let owner: Launcher
  private var window: NSWindow?
  @Published var tab = SettingsTab.general {
    didSet { if tab != .icons { cancelReport() } }
  }
  enum ReportState {
    case idle, preparing, copied, failed

    @MainActor var title: String {
      switch self {
      case .idle: localized("复制诊断报告")
      case .preparing: localized("正在生成…")
      case .copied: localized("已复制")
      case .failed: localized("未能复制，点此重试")
      }
    }
  }
  @Published private(set) var reportState = ReportState.idle
  private var reportTask: Task<Void, Error>?
  private let defaults = UserDefaults.iLand
  private let key = "backgroundTransparencyPercent"

  init(_ owner: Launcher) {
    self.owner = owner
    transparency = min(100, max(0, defaults.double(forKey: key)))
  }

  @Published var transparency: Double {
    didSet {
      defaults.set(transparency, forKey: key)
      updateBackdrop()
    }
  }

  func updateBackdrop() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    owner.root.backdrop.fillColor = NSColor.black.withAlphaComponent(1 - transparency / 100).cgColor
    CATransaction.commit()
  }

  func show(tab requested: SettingsTab? = nil) {
    if let requested { tab = requested }
    if window == nil {
      let panel = SettingsWindow(contentViewController: NSHostingController(rootView: SettingsPage(model: self)))
      panel.requestQuit = { [weak self] in self?.confirmQuit() }
      panel.title = localized("iLand 设置")
      panel.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      panel.collectionBehavior = .moveToActiveSpace
      panel.setContentSize(NSSize(width: 820, height: 600))
      panel.isReleasedWhenClosed = false
      panel.delegate = self
      panel.center()
      panel.setFrameAutosaveName("iLandSettings")
      window = panel
    }
    guard let window else { return }
    if NSApp.isHidden { NSApp.unhide(nil) }
    NSApp.activate()
    if window.isMiniaturized { window.deminiaturize(nil) }
    fitToDisplays()
    window.makeKeyAndOrderFront(nil)
    refresh()
  }

  // Preserve a usable saved position. If its display disappeared, center the
  // window on the screen under the pointer, shrinking only when necessary.
  static func fittedFrame(_ frame: CGRect, screens: [CGRect], pointer: CGPoint) -> CGRect {
    guard !screens.contains(where: { $0.contains(frame) }),
      let target = screens.first(where: { $0.contains(pointer) }) ?? screens.first
    else { return frame }
    let width = min(frame.width, target.width)
    let height = min(frame.height, target.height)
    return CGRect(x: target.midX - width / 2, y: target.midY - height / 2, width: width, height: height)
  }

  func fitToDisplays() {
    guard let window, !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
    let frame = Self.fittedFrame(window.frame, screens: NSScreen.screens.map(\.visibleFrame),
                                 pointer: NSEvent.mouseLocation)
    if frame != window.frame { window.setFrame(frame, display: true) }
  }

  func close() { window?.performClose(nil) }

  func refreshLanguage() {
    window?.title = localized("iLand 设置")
    objectWillChange.send()
  }

  func confirmQuit() {
    guard !owner.busy else { return }
    confirm(localized("要退出 iLand 吗？"), action: localized("退出 iLand"),
            detail: localized("退出后，iLand 隐藏的图标会自动回到系统菜单栏。下次打开时会保留你的收纳设置和排序。")) {
      NSApp.terminate(nil)
    }
  }

  func confirmClearHiding() {
    confirm(localized("清除全部隐藏设置？"), action: localized("清除设置"),
            detail: localized("所有应用的隐藏选择都会清除，包括未运行的应用。岛内图标和排序会保留，以后需要逐个重新选择要隐藏的图标。")) { [weak self] in
      self?.owner.restoreAllOriginals()
    }
  }

  private func confirm(_ title: String, action: String, detail: String,
                       onConfirm: @escaping @MainActor () -> Void) {
    guard let window, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    let cancel = alert.addButton(withTitle: localized("取消"))
    let accept = alert.addButton(withTitle: action)
    accept.hasDestructiveAction = true
    accept.keyEquivalent = ""
    cancel.keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { response in
      if response == .alertSecondButtonReturn { onConfirm() }
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    owner.refreshSystemLanguage(notification)
    refresh()
  }
  func windowWillClose(_ notification: Notification) { cancelReport() }
  func windowDidMiniaturize(_ notification: Notification) { cancelReport() }

  func copyReport(to board: NSPasteboard = .general) {
    guard tab == .icons, reportState != .preparing else { return }
    reportTask?.cancel()
    let snapshot = MenuInspection(owner)
    let revision = board.changeCount
    reportState = .preparing
    reportTask = Task { [weak self] in
      guard let result = await snapshot.read(), !Task.isCancelled, let self else { return }
      // Don't overwrite something the user copied while an app was slow to respond.
      reportState = board.changeCount == revision && result.copy(to: board) ? .copied : .failed
      try await Task.sleep(for: .seconds(2))
      reportState = .idle
      reportTask = nil
    }
  }

  private func cancelReport() {
    guard let reportTask else { return }
    reportTask.cancel()
    self.reportTask = nil
    reportState = .idle
  }

  func refresh() {
    if window?.isVisible == true { objectWillChange.send() }
  }
}

// These preferences can change from either the guide or the settings window.
extension IslandSettings {
  func refreshPreferences() {
    owner.guide?.objectWillChange.send()
    refresh()
  }

  var petSidePicker: some View {
    Picker(localized("位置"), selection: Binding(get: { self.owner.pet.side }, set: { side in
      self.owner.pet.select(side: side)
      self.refreshPreferences()
    })) {
      ForEach(PetSide.allCases, id: \.self) { Text($0.title).tag($0) }
    }.pickerStyle(.segmented)
  }

  @ViewBuilder var loginItemControl: some View {
    if AppSetup.loginState == .mixed {
      Button(localized("在系统设置中批准登录启动…")) { self.owner.toggleLogin() }
    } else {
      Toggle(isOn: Binding(get: { AppSetup.loginState == .on }, set: { _ in
        self.owner.toggleLogin()
        self.refreshPreferences()
      })) {
        Text(localized("登录时启动")).frame(maxWidth: .infinity, alignment: .leading)
      }.toggleStyle(.switch)
    }
  }
}

enum SettingsTab: CaseIterable {
  case general, icons, music, pet, about

  @MainActor var label: (title: String, symbol: String) {
    switch self {
    case .general: (localized("通用"), "gearshape")
    case .icons: (localized("菜单栏"), "menubar.rectangle")
    case .music: (localized("音乐"), "waveform")
    case .pet: (localized("宠物"), "cat.fill")
    case .about: (localized("关于"), "info.circle")
    }
  }
}

private struct UpdateSettings: View {
  @ObservedObject var updates: AppUpdates

  var body: some View {
    if updates.failedToStart {
      Text(localized("无法启动更新服务")).foregroundStyle(.secondary)
    } else if let feed = updates.feed {
      Section {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            if let version = updates.reminder {
              Text(localized("发现新版本 \(version)")).fontWeight(.medium)
            } else {
              Text(localized("软件更新"))
            }
            if let date = updates.lastCheck {
              let time = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
                .locale(Localization.locale))
              Text(localized("上次检查：\(time)")).font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer()
          Button(updates.reminder == nil ? localized("检查更新…") : localized("查看更新…")) {
            updates.check()
          }.disabled(!updates.canCheck).fixedSize()
        }
        Toggle(localized("自动检查更新"), isOn: Binding(get: { updates.automaticChecks },
                                                  set: updates.setAutomaticChecks))
        Toggle(localized("自动下载并安装"), isOn: Binding(get: { updates.automaticInstall },
                                                   set: updates.setAutomaticInstall))
          .disabled(!updates.automaticChecks)
      } footer: {
        VStack(alignment: .leading, spacing: 4) {
          if feed.channel == .local { Text(localized("开发版仅检查这台 Mac 上的本地更新。")) }
          if feed.channel == .beta { Text(localized("当前接收内测版更新。")) }
          Text(localized("每天检查一次。开启自动安装后，更新会在退出 iLand 时安装。"))
        }
      }
    }
  }
}

private struct SettingsPage: View {
  @ObservedObject var model: IslandSettings
  private var tab: SettingsTab { model.tab }
  private var owner: Launcher { model.owner }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
          Text(verbatim: "iLand Community").font(.headline)
        }.padding(.bottom, 14)
        ForEach(SettingsTab.allCases, id: \.self) { item in
          let label = item.label
          Button { model.tab = item } label: {
            HStack(spacing: 10) {
              Image(systemName: label.symbol).frame(width: 18)
              Text(label.title).lineLimit(1)
              if item == .about && owner.updates.reminder != nil {
                Circle().fill(.orange).frame(width: 6, height: 6)
              }
              Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(tab == item ? Color.accentColor.opacity(0.16) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(tab == item ? .isSelected : [])
        }
        Spacer()
        Divider()
        Button { model.confirmQuit() } label: {
          Label(localized("退出 iLand"), systemImage: "power").foregroundStyle(.secondary)
        }.buttonStyle(.plain).padding(10)
      }
      .padding(14).frame(minWidth: 166).fixedSize(horizontal: true, vertical: false)
      .background(.thinMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        Text(tab.label.title).font(.title2.bold()).padding(.leading, 22).padding(.top, 20)
        if tab == .icons { recoveryControls }
        Form {
          switch tab {
          case .general: general
          case .icons: icons
          case .music: music
          case .pet: pet
          case .about:
            about
            UpdateSettings(updates: owner.updates)
          }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).toggleStyle(.switch)
        .id(tab)
      }
    }
    .frame(minWidth: 660, maxWidth: .infinity, minHeight: 446, maxHeight: .infinity)
    .environment(\.locale, Localization.locale)
    .background(Color(nsColor: .windowBackgroundColor))
    .onExitCommand { model.close() }
  }

  private func binding<T>(_ value: T, set: @escaping (T) -> Void) -> Binding<T> {
    Binding(get: { value }, set: { newValue in
      set(newValue)
      model.refresh()
    })
  }

  private func binding<T>(_ key: ReferenceWritableKeyPath<Launcher, T>) -> Binding<T> {
    binding(owner[keyPath: key]) { owner[keyPath: key] = $0 }
  }

  private var about: some View {
    VStack(spacing: 8) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
      Text(verbatim: "iLand Community").font(.title.bold())
      let info = Bundle.main.infoDictionary
      let version = info?["CFBundleShortVersionString"] as? String
      let build = info?["CFBundleVersion"] as? String
      Text(version.map { localized("版本 \($0)") + (build.map { " (\($0))" } ?? "") } ?? localized("开发版"))
        .foregroundStyle(.secondary).textSelection(.enabled)
      Button(localized("重新查看引导")) { owner.showGuide() }.padding(.top, 4)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 12)
  }

  @ViewBuilder private var general: some View {
    Section {
      Picker(selection: binding(Localization.selection, set: owner.selectLanguage)) {
        ForEach(AppLanguage.allCases, id: \.self) { language in
          Text(verbatim: language.title).tag(language)
        }
      } label: {
        Label(localized("语言"), systemImage: "globe")
      }
    }
    Section(localized("灵动岛")) {
      Picker(localized("展开方式"), selection: binding(owner.combined, set: owner.setCombined)) {
        Text(localized("分区展开")).tag(false)
        Text(localized("合并展开")).tag(true)
      }.pickerStyle(.segmented)
      Toggle(localized("固定展开"), isOn: binding(\.pinned))
      let screens = NSScreen.screens
      if let current = owner.panel.screen ?? screens.first {
        Picker(localized("显示器"), selection: binding(current, set: owner.recovery.selectDisplay)) {
          ForEach(screens, id: \.self) { screen in
            Text(screen.localizedName).tag(screen)
          }
        }
      }
      LabeledContent(localized("背景透明度")) {
        Slider(value: $model.transparency, in: 0...100, step: 1)
          .frame(width: 170).accessibilityLabel(localized("背景透明度"))
        Text(localized("\(Int(model.transparency))%")).monospacedDigit().frame(width: 48, alignment: .trailing)
      }
    }
    Section(localized("系统事件")) {
      HStack {
        Toggle(localized("灵动提示"), isOn: binding(\.eventsEnabled))
        Button(localized("预览")) { owner.previewEvent() }.help(localized("每次点击切换一个示例"))
      }
    }
    if AppSetup.isPackaged {
      Section(localized("系统")) {
        model.loginItemControl
        LabeledContent(localized("辅助功能")) {
          Text(AXIsProcessTrusted() ? localized("已授权") : localized("未授权，收纳已暂停")).foregroundStyle(.secondary)
          Button(localized("使用与权限…")) { owner.showGuide(from: .collect) }
        }
      }
    }
  }

  // Keep the reversible action above the scrolling list, including on reopen.
  private var recoveryControls: some View {
    let count = owner.entries.count { $0.managed == true }
    let paused = owner.safety.reason != nil
    let issue = owner.recovery.issue
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          if let reason = owner.safety.reason {
            Text(reason).font(.headline)
            Text(count > 0 ? localized("收纳选择和排序已保留。点「恢复收纳」可重新隐藏。") : localized("恢复收纳后，可重新选择要隐藏的图标。"))
              .foregroundStyle(.secondary)
          } else if count > 0 {
            Text(localized("已选择隐藏 \(count) 个图标")).font(.headline)
            Text(localized("暂停隐藏会保留收纳选择和排序。")).foregroundStyle(.secondary)
          } else {
            Text(localized("未设置隐藏")).font(.headline)
            Text(localized("可在下方逐个选择要隐藏的图标。")).foregroundStyle(.secondary)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        Button(paused ? localized("恢复收纳") : localized("显示全部原图标")) { owner.setHidingPaused(!paused) }
          .buttonStyle(.borderedProminent)
          .fixedSize()
          .disabled(paused ? issue != nil : count == 0)
      }
      if let issue {
        Text(issue).foregroundStyle(.secondary)
      } else if let legacy = owner.hiding.spacer, !paused {
        Text(legacy.guidance)
          .foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    .padding(.horizontal, 20).padding(.top, 14)
  }

  @ViewBuilder private var icons: some View {
    Section {
      if owner.entries.isEmpty {
        Text(localized("尚未添加图标")).foregroundStyle(.secondary)
      }
      ForEach(Array(zip(owner.entries, owner.buttons).enumerated()), id: \.offset) { index, pair in
        let (entry, button) = pair
        HStack {
          if let image = button.image {
            Image(nsImage: image).resizable().scaledToFit().frame(width: 22, height: 20)
          }
          Text(entry.label).lineLimit(1).help(entry.label)
          Spacer()
          Button(entry.managed == true ? localized("放回菜单栏") : localized("隐藏原图标")) {
            owner.manage(entry, remove: false)
          }.fixedSize().disabled(entry.managed != true && (owner.hidingIssue != nil
            || entry.hasKnownSiblings || !owner.icons.active.contains(index)))
          Button { owner.manage(entry, remove: true) } label: {
            Image(systemName: "minus.circle")
          }.buttonStyle(.borderless).help(localized("从灵动岛移除")).accessibilityLabel(localized("移除\(entry.label)"))
        }
      }
    } header: {
      HStack {
        Text(localized("管理图标"))
        Spacer()
        Button(localized("清除全部隐藏设置…")) { model.confirmClearHiding() }
          .buttonStyle(.plain).foregroundStyle(.secondary)
          .disabled(!owner.entries.contains { $0.managed == true })
      }
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        Text(localized("按住 ⌘ 拖入或排序。放回菜单栏会保留岛内入口，点减号可移除。\n找不到灵动岛时，从「应用程序」再次打开 iLand 即可回到这里。"))
        if #available(macOS 27, *) {
          Button(localized("菜单栏图标缓存 · 屏幕录制权限…")) {
            MenuSnapshot.openAccess()
          }.buttonStyle(.link)
        }
        Button(model.reportState.title) { model.copyReport() }
          .buttonStyle(.link).disabled(model.reportState == .preparing)
          .help(localized("按列表顺序编号，不含应用名称和路径。只复制到剪贴板，不会自动发送。"))
      }
    }
  }

  @ViewBuilder private var music: some View {
    Section {
      Toggle(localized("正在播放"), isOn: binding(\.playback.enabled))
      if owner.playback.enabled && owner.playback.unavailable {
        LabeledContent(localized("媒体组件暂不可用")) {
          Button(localized("重试")) { owner.playback.start() }
        }
      }
    } footer: {
      Text(localized("播放时显示封面和自然律动，展开后可控制播放和切换系统音频输出。律动根据播放进度模拟，不采集音频。"))
    }
    Section {
      Toggle(localized("封面取色"), isOn: binding(\.player.usesArtworkColor))
    } header: { Text(localized("音乐外观")) } footer: {
      Text(localized("点击歌名或封面打开播放器。双指左右滑动切歌，拖动音量条或使用滚轮调节系统音量。拖动进度条预览，松开后跳转。"))
    }.disabled(!owner.playback.enabled)
    Section {
      HStack {
        Text(owner.player.lyricsFolder?.lastPathComponent ?? localized("未选择歌词文件夹")).lineLimit(1)
        Spacer()
        Button(localized("选择文件夹…")) {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          if panel.runModal() == .OK { owner.player.lyricsFolder = panel.url; model.refresh() }
        }
        if owner.player.lyricsFolder != nil {
          Button(localized("清除")) { owner.player.lyricsFolder = nil; model.refresh() }
        }
      }
      Stepper(value: binding(\.player.advance), in: -10...10, step: 0.1) {
        let offset = String(format: "%+.1f", locale: Localization.locale, owner.player.advance)
        Text(localized("歌词提前量  \(offset) 秒")).monospacedDigit()
      }.disabled(owner.player.lyricsFolder == nil)
    } header: { Text(localized("单行歌词")) } footer: {

      Text(localized("匹配本地 UTF-8 文件「歌手 - 歌名.lrc」或「歌名.lrc」。歌词显示在歌手位置，负值表示延后。"))
    }.disabled(!owner.playback.enabled)
    Section(localized("律动样式")) {
      ForEach(PulseStyle.allCases, id: \.self) { style in
        option(style.title, image: style.preview, selected: owner.player.pulse.style == style) {
          owner.player.pulse.select(style)
        }
      }
    }.disabled(!owner.playback.enabled)
  }

  @ViewBuilder private var pet: some View {
    Section {
      model.petSidePicker
    } footer: {
      Text(localized("收起时小猫会探头，展开时会趴下看图标，闲久了还会打盹。"))
    }
    Section(localized("皮肤")) {
      ForEach(Kitten.bundled, id: \.id) { skin in
        option(skin.title, image: skin.thumbnail, selected: owner.pet.skin.id == skin.id) {
          owner.pet.select(skin: skin)
        }
      }
    }
  }

  private func option(_ title: String, image: NSImage, selected: Bool,
                      action: @escaping () -> Void) -> some View {
    Button {
      action()
      model.refresh()
    } label: {
      HStack(spacing: 14) {
        Image(nsImage: image).frame(width: 36, height: 30)
        Text(title)
        Spacer()
        if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }
}
