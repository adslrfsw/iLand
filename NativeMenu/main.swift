import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if AppSetup.isPackaged, let id = Bundle.main.bundleIdentifier,
  NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
    $0.processIdentifier != getpid() && !$0.isTerminated
  })
{
  exit(0)
}
Localization.load(from: .iLand)
let launcher = Launcher()
app.delegate = launcher
// Also stop the media stream when the demo is restarted from the command line.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { NSApp.terminate(nil) }
termination.resume()
if let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main {
  DispatchQueue.main.async {
    launcher.show(on: screen)
    if AppSetup.isPackaged && FirstRunGuide.shouldPresent() {
      launcher.showGuide()
    }
  }
  app.run()
}
