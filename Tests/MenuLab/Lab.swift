import AppKit
import Combine

struct SampleState {
  enum Phase: String {
    case idle = "未启动", starting = "启动中", active = "运行中"
    case cycling = "已撤下", stopping = "停止中", restarting = "重启中"
  }
  var phase = Phase.idle
  var pid: pid_t?
  var actions = 0
  var value: Int?

  mutating func receive(_ event: SampleEvent) -> String? {
    switch event {
    case .created:
      if phase == .starting || phase == .cycling { phase = .active }
      return "已创建菜单栏入口"
    case .removed:
      return "已撤下入口，3 秒后重建"
    case .reading(let n):
      value = n
      return nil
    case .info(let text):
      return text
    case .action(let name):
      actions += 1
      return "\(name)  ·  第 \(actions) 次回调"
    }
  }
}

struct LogEntry: Identifiable {
  let id = UUID()
  let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
  let sample: Sample
  let pid: pid_t?
  let message: String
  var source: String { sample.title + (pid.map { " · \($0)" } ?? "") }
}

@MainActor final class Lab: ObservableObject {
  @Published private var states = [Sample: SampleState]()
  @Published private(set) var events = [LogEntry]()
  private var processes = [Sample: Process]()
  private let helpers: URL

  init(app: URL = Bundle.main.bundleURL) {
    helpers = app.appending(path: "Contents/Helpers")
  }

  subscript(_ sample: Sample) -> SampleState { states[sample] ?? SampleState() }

  private func log(_ sample: Sample, _ message: String) {
    events.insert(LogEntry(sample: sample, pid: self[sample].pid, message: message), at: 0)
    if events.count > 200 { events.removeLast() }
  }

  func clear() {
    events.removeAll()
    for sample in Sample.allCases { states[sample, default: SampleState()].actions = 0 }
  }

  var report: String {
    let header = "iLand Community Menu Lab · macOS " + ProcessInfo.processInfo.operatingSystemVersionString
    let lines = events.reversed().map { "\($0.time)  \($0.source)  \($0.message)" }
    return ([header] + lines).joined(separator: "\n")
  }

  func start(_ sample: Sample, onDemand: Bool = false) {
    guard self[sample].phase == .idle, processes[sample] == nil else { return }
    let url = helpers.appending(path: sample.rawValue + ".app")
    guard let bundle = Bundle(url: url), bundle.bundleIdentifier == sample.bundleID,
      let executable = bundle.executableURL
    else { log(sample, "样本缺失，请重新解压完整应用"); return }
    guard NSRunningApplication.runningApplications(withBundleIdentifier: sample.bundleID).isEmpty
    else { log(sample, "另一个同名样本正在运行"); return }
    let process = Process()
    let output = Pipe()
    process.executableURL = executable
    process.arguments = onDemand ? ["--sample", "--on-demand"] : ["--sample"]
    process.standardInput = Pipe()
    process.standardOutput = output
    do { try process.run() } catch {
      log(sample, "启动失败 · " + error.localizedDescription)
      return
    }
    processes[sample] = process
    states[sample] = SampleState(phase: .starting, pid: process.processIdentifier, actions: self[sample].actions)
    log(sample, "启动样本")
    // FileHandle.bytes can serialize reads across pipes. A silent sample must
    // never delay another sample's readings, exit, or action callbacks.
    DispatchQueue.global(qos: .utility).async {
      let handle = output.fileHandleForReading
      var buffer = Data()
      while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let end = buffer.firstIndex(of: 10) {
          let event = try? JSONDecoder().decode(SampleEvent.self, from: buffer[..<end])
          buffer.removeSubrange(...end)
          DispatchQueue.main.async {
            guard let event else { self.log(sample, "无法解析样本事件"); return }
            if let message = self.states[sample]?.receive(event) { self.log(sample, message) }
          }
        }
      }
      process.waitUntilExit()
      DispatchQueue.main.async { self.finished(sample, status: process.terminationStatus) }
    }
  }

  private func finished(_ sample: Sample, status: Int32) {
    processes[sample] = nil
    log(sample, status == 0 ? "进程已退出" : "进程中断 · \(status)")
    let restart = self[sample].phase == .restarting
    states[sample] = SampleState(phase: restart ? .restarting : .idle, actions: self[sample].actions)
    if restart {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        guard self[sample].phase == .restarting else { return }
        self.states[sample]?.phase = .idle
        self.start(sample)
      }
    }
  }

  func cycle(_ sample: Sample) {
    guard self[sample].phase == .active, let pipe = processes[sample]?.standardInput as? Pipe else { return }
    do {
      try pipe.fileHandleForWriting.write(contentsOf: Data("cycle\n".utf8))
      states[sample]?.phase = .cycling
    } catch { log(sample, "撤下请求失败 · " + error.localizedDescription) }
  }

  func stop(_ sample: Sample, restart: Bool = false) {
    guard self[sample].phase != .idle else { return }
    guard let process = processes[sample] else { states[sample]?.phase = .idle; return }
    states[sample]?.phase = restart ? .restarting : .stopping
    if let input = process.standardInput as? Pipe { try? input.fileHandleForWriting.close() }
    Task {
      try? await Task.sleep(for: .seconds(2))
      if process.isRunning { process.terminate() }
    }
  }

  func stopAll() {
    for sample in Sample.allCases { stop(sample) }
  }
}
