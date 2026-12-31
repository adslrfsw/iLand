import SwiftUI

private final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct MenuLab: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var lab = Lab()

  init() { signal(SIGPIPE, SIG_IGN) }

  var body: some Scene {
    Window("iLand Menu Lab", id: "lab") {
      Dashboard(lab: lab)
        .onDisappear { lab.stopAll() }
    }
    .defaultSize(width: 780, height: 620)
  }
}

private extension Sample {
  var presentation: (symbol: String, hint: String) {
    switch self {
    case .menu: ("line.3.horizontal.circle", "检查勾选、子菜单和禁用项")
    case .popover: ("bubble.left", "核对尖角位置，点击「记录一次」")
    case .meter: ("chart.bar.fill", "每 2 秒变更宽度，可在菜单中暂停")
    case .pair: ("square.split.2x1", "同一进程的 A 和 B，分别检查回调")
    }
  }
}

private struct Dashboard: View {
  @ObservedObject var lab: Lab

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("菜单栏测试").font(.title.bold())
        Spacer()
        Button("全部停止") { lab.stopAll() }
          .disabled(Sample.allCases.allSatisfy { lab[$0].phase == .idle })
        Button("全部启动") {
          for sample in Sample.allCases { lab.start(sample) }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!Sample.allCases.contains { lab[$0].phase == .idle })
      }
      if #available(macOS 27, *), !Bundle.main.bundleURL.path.hasPrefix("/Applications/") {
        Label("建议先将测试工具移入「应用程序」再打开，避免系统无法识别样本图标。", systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      } else {
        Text("逐个启动样本，按住 ⌘ 将图标向下拖入 iLand。图标较多时，先展开菜单栏的折叠箭头。")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      VStack(spacing: 0) {
        ForEach(Sample.allCases, id: \.self) { sample in
          if sample != .menu { Divider().padding(.leading, 58) }
          row(sample, lab[sample])
        }
      }
      .background(.background, in: RoundedRectangle(cornerRadius: 12))
      HStack {
        Text("样本记录").font(.headline)
        Text("仅统计操作回调，隐藏效果需目视确认。").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("清空") { lab.clear() }.disabled(lab.events.isEmpty)
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(lab.report, forType: .string)
        } label: {
          Label("复制记录", systemImage: "doc.on.doc")
        }
        .disabled(lab.events.isEmpty)
      }
      Group {
        if lab.events.isEmpty {
          Text("启动样本后，这里会显示进程变化和菜单操作。").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(lab.events) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                  Text(entry.time).foregroundStyle(.secondary).monospacedDigit()
                  Text(entry.source).foregroundStyle(.secondary).frame(width: 144, alignment: .leading)
                  Text(entry.message).frame(maxWidth: .infinity, alignment: .leading)
                }
              }
            }.padding(14).textSelection(.enabled)
          }.defaultScrollAnchor(.top)
        }
      }
      .frame(minHeight: 100)
      .background(.background, in: RoundedRectangle(cornerRadius: 12))
    }
    .padding(22)
    .frame(minWidth: 744, minHeight: 560)
  }

  private func row(_ sample: Sample, _ state: SampleState) -> some View {
    let (symbol, hint) = sample.presentation
    let running = state.phase == .active
    let stopped = state.phase == .idle
    return HStack(spacing: 12) {
      Image(systemName: symbol).font(.system(size: 19, weight: .medium))
        .frame(width: 32, height: 32).foregroundStyle(Color.accentColor)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(sample.title).font(.headline)
          if let value = state.value, running {
            Text("\(value)%").monospacedDigit().foregroundStyle(.secondary)
          }
        }
        Text(hint).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Text(state.phase.rawValue).foregroundStyle(running ? Color.accentColor : .secondary)
      Text("\(state.actions) 次").monospacedDigit().frame(minWidth: 44, alignment: .trailing)
        .help("本轮累计操作回调")
      HStack(spacing: 8) {
        Button("撤下 3 秒") { lab.cycle(sample) }
          .disabled(!running).help("保持进程运行，移除入口后重新创建")
        Button("重启") { lab.stop(sample, restart: true) }
          .disabled(!running).help("退出样本进程，1 秒后重新启动")
        Button(stopped ? "启动" : "停止") {
          if stopped { lab.start(sample) } else { lab.stop(sample) }
        }.disabled(state.phase == .stopping)
      }
    }.padding(.horizontal, 14).frame(height: 62)
  }
}
