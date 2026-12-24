import AppKit

// Installed as a login item only by an explicit action in Uninstall Settings.
// No write access or clean-up operation is offered by this helper.
@main @MainActor
final class TrashReminderAgent: NSObject, NSApplicationDelegate {
  private var monitor: TrashMonitor?

  static func main() {
    let delegate = TrashReminderAgent()
    let app = NSApplication.shared
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    monitor = TrashMonitor(
      changed: { urls in
        // The main window runs its own monitor. Avoid duplicate prompts and
        // never relaunch the app to report a removal it just performed.
        guard
          NSRunningApplication.runningApplications(withBundleIdentifier: "local.mac.tidybay")
            .isEmpty
        else { return }
        let host = (0..<4).reduce(Bundle.main.bundleURL) { url, _ in url.deletingLastPathComponent()
        }
        guard Bundle(url: host)?.bundleIdentifier == "local.mac.tidybay" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: host, configuration: configuration)
      }, status: { _ in })
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
      NSWorkspace.didWakeNotification,
    ] {
      center.addObserver(self, selector: #selector(refresh), name: event, object: nil)
    }
    refresh()
  }

  @objc private func refresh() { monitor?.update(TrashMonitor.locations()) }
}
