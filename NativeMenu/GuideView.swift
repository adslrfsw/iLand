import SwiftUI

struct GuideView: View {
  @ObservedObject var guide: FirstRunGuide
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  private var owner: Launcher { guide.owner }
  private var needsAccess: Bool { guide.step == .collect && !guide.trusted }

  private var offerSnapshot: Bool { guide.step == .collect && guide.needsSnapshotAccess }

  private var illustrationHeight: CGFloat {
    switch guide.step {
    case .welcome: 228
    case .tour: 195
    case .collect: 177
    case .pet: 126
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      GuideArtwork(guide: guide)
        .frame(height: illustrationHeight).clipped()
        .overlay(alignment: .top) { navigation }
      HStack(spacing: 5) {
        ForEach(GuideStep.allCases, id: \.self) { step in
          Capsule().fill(step == guide.step ? Color.orange : Color.secondary.opacity(0.25))
            .frame(width: step == guide.step ? 20 : 5, height: 5)
        }
      }
      .accessibilityHidden(true)
      .padding(.top, 20)
      VStack(spacing: 14) {
        switch guide.step {
        case .welcome:
          heading(localized("欢迎使用 iLand"))
          detail(localized("在屏幕顶部收纳图标、控制音乐，\n还有一只小猫陪你。"))
        case .tour: tour
        case .collect: collect
        case .pet: preferences
        }
      }
      .padding(.horizontal, 36)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .id(guide.step).transition(.opacity)
      action
    }
    .frame(width: FirstRunGuide.size.width, height: FirstRunGuide.size.height)
    .background(scheme == .dark ? Color(white: 0.115) : .white)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: guide.step)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: guide.zone)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: guide.collected)
    .environment(\.locale, Localization.locale)
    .onExitCommand { guide.finish() }
  }

  private var navigation: some View {
    HStack {
      if guide.step != .welcome {
        Button(action: guide.back) {
          Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
            .frame(width: 30, height: 30).contentShape(Circle())
        }
        .background(.black.opacity(0.27), in: Circle())
        .accessibilityLabel(localized("上一步"))
      }
      Spacer()
      Button(action: guide.finish) {
        Group {
          if guide.step == .pet {
            Image(systemName: "xmark").frame(width: 30)
          } else {
            Text(localized("跳过")).padding(.horizontal, 13)
          }
        }
        .frame(height: 30).background(.black.opacity(0.27), in: Capsule())
      }
      .accessibilityLabel(guide.step == .pet ? localized("关闭") : localized("跳过"))
      .keyboardShortcut("w", modifiers: .command)
    }
    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
    .buttonStyle(.plain).padding(16)
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.system(size: guide.step == .welcome ? 30 : 24, weight: .bold, design: .rounded))
      .lineLimit(1).minimumScaleFactor(0.74).accessibilityAddTraits(.isHeader)
  }

  private func detail(_ text: String) -> some View {
    Text(text).font(.system(size: 15)).foregroundStyle(.secondary)
      .multilineTextAlignment(.center).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var tour: some View {
    heading(localized("认识你的灵动岛"))
    HStack(spacing: 6) {
      ForEach(GuideZone.allCases, id: \.self) { zone in
        let selected = guide.zone == zone
        let label = zone.label
        Button {
          guide.select(zone)
        } label: {
          Label(label.title, systemImage: label.symbol)
            .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 12).frame(height: 34)
            .background(selected ? Color.orange.opacity(0.22) : Color.secondary.opacity(0.09), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    Group {
      if guide.zone == .settings {
        detail(localized("展开后，点左上角的齿轮进入设置。也可以从「应用程序」重新打开 iLand。"))
      } else if owner.combined {
        detail(localized("已开启合并展开。把指针移到屏幕顶部中央，收纳和播放器会一起展开。"))
      } else if guide.zone == .music {
        detail(localized("播放音乐时，把指针移到左侧封面或右侧律动上，就能控制播放。"))
      } else {
        detail(localized("试试把指针移到屏幕顶部中央，看看收纳的图标。移开就会收起。"))
      }
    }.frame(height: 55)
  }

  @ViewBuilder private var collect: some View {
    if needsAccess {
      let access = owner.hiding.policy != nil ? localized("隐私与安全") : localized("隐私与安全性 → 辅助功能")
      heading(localized("收纳第一个图标"))
      detail(localized("在「\(access)」中允许 iLand 操作菜单栏图标。音乐和宠物无需此权限。"))
    } else if offerSnapshot {
      heading(localized("保存原图标（可选）"))
      detail(localized("允许屏幕录制后，iLand 会在拖动前预览菜单栏图标，仅将收纳的图标保存在本机。不录音，跳过也能收纳。"))
    } else if guide.collected {
      heading(localized("图标已加入灵动岛"))
      detail(localized("按住 ⌘ 拖动图标可以排序，拖回菜单栏就能移出。"))
    } else {
      heading(owner.entries.isEmpty ? localized("收纳第一个图标") : localized("试试拖入一个图标"))
      if let issue = guide.issue {
        detail(issue)
      } else {
        Label(localized("已授权"), systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green).font(.system(size: 13, weight: .medium))
        detail(localized("按住 ⌘，把第三方应用的菜单栏图标拖进灵动岛，看到「松开添加」后松手。"))
      }
      if let spacer = owner.hiding.spacer {
        Text(spacer.guidance)
          .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
    }
  }

  @ViewBuilder private var preferences: some View {
    heading(localized("选择你的宠物"))
    HStack(spacing: 10) {
      ForEach(Kitten.bundled, id: \.id) { skin in
        let selected = owner.pet.skin.id == skin.id
        Button {
          owner.pet.select(skin: skin)
          owner.settings.refreshPreferences()
        } label: {
          VStack(spacing: 6) {
            Image(nsImage: skin.sprite(.idle, scale: 2)).interpolation(.none).accessibilityHidden(true)
            Text(skin.title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
          }
          .frame(maxWidth: .infinity).frame(height: 82)
          .background(selected ? Color.orange.opacity(0.12) : Color.secondary.opacity(0.08),
                      in: RoundedRectangle(cornerRadius: 14))
          .overlay { if selected { RoundedRectangle(cornerRadius: 14).strokeBorder(.orange, lineWidth: 2) } }
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    HStack {
      Text(localized("位置"))
      Spacer()
      owner.settings.petSidePicker.labelsHidden()
    }
    if AppSetup.isPackaged { owner.settings.loginItemControl }
  }

  private var actionTitle: String {
    if needsAccess { return localized("打开辅助功能设置") }
    if offerSnapshot { return localized("授权屏幕录制") }
    return guide.step == .pet ? localized("开始使用") : localized("下一步")
  }

  private var action: some View {
    VStack(spacing: 10) {
      Button {
        if needsAccess { AppSetup.openAccessibilitySettings() }
        else if offerSnapshot {
          MenuSnapshot.openAccess()
          guide.syncAccess()
        } else { guide.advance() }
      } label: {
        HStack(spacing: 9) {
          Text(actionTitle)
          Image(systemName: (needsAccess || offerSnapshot) ? "arrow.up.right" : (guide.step == .pet ? "checkmark" : "arrow.right"))
            .fontWeight(.bold).accessibilityHidden(true)
        }.frame(minWidth: 220)
      }
      .buttonStyle(GuideAction()).keyboardShortcut(.defaultAction)
      if needsAccess || offerSnapshot {
        Button(localized("稍后再说")) {
          if offerSnapshot { guide.skipSnapshot() } else { guide.advance() }
        }.buttonStyle(.plain).foregroundStyle(.secondary)
      }
    }
    .padding(.bottom, guide.step == .welcome ? 34 : 24)
  }
}

private struct GuideAction: ButtonStyle {
  @Environment(\.colorScheme) private var scheme
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 15, weight: .semibold))
      .padding(.horizontal, 26).frame(height: 46)
      .foregroundStyle(scheme == .dark ? .black : .white)
      .background(scheme == .dark ? .white : Color(white: 0.08), in: Capsule())
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Capsule())
  }
}
