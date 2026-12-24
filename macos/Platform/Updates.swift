import Sparkle
import SwiftUI

@MainActor
final class Updates: ObservableObject {
  private let controller = SPUStandardUpdaterController(
    startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
  @Published private(set) var canCheck = false
  @Published private(set) var checks = false
  @Published private(set) var downloads = false
  @Published private(set) var allowsDownloads = false

  init() {
    let updater = controller.updater
    updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
    updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$downloads)
    updater.publisher(for: \.allowsAutomaticUpdates).assign(to: &$allowsDownloads)
  }

  func check() { controller.checkForUpdates(nil) }
  func setChecks(_ value: Bool) { controller.updater.automaticallyChecksForUpdates = value }
  func setDownloads(_ value: Bool) { controller.updater.automaticallyDownloadsUpdates = value }
}
