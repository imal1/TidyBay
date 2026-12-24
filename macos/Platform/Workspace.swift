import SwiftUI

enum Destination: Hashable {
  case overview, disks, uninstall, caches, visibility
  case tool(ToolKind)
}

@MainActor
final class Workspace: ObservableObject {
  @Published var selection: Destination? = .disks
  @Published var showPermissions = false
  @Published var volumes: [Volume] = []
  @Published var scans: [ScanModel] = []
  @Published private(set) var displayedScan: UUID?
  @Published private(set) var enabledExtras: Set<ToolKind>
  private let defaults: UserDefaults
  private static let extrasKey = "sidebar.enabledExtras"
  @Published var favorites: [String] = UserDefaults.standard.stringArray(forKey: "pinnedFolders") ?? []
  let caches = CacheModel()
  let visibility = VisibilityModel()
  let tools = ToolLibrary()
  var maintenanceInProgress: Bool {
    caches.flushing != nil || caches.cleaning || visibility.restarting || visibility.busy
      || tools.performing || uninstall.busy || scans.contains(where: { $0.executing })
  }
  let uninstall = UninstallModel()
  let reminders = TrashReminders()
  private var incoming: [URL] = []
  private var opening: Task<Void, Never>?
  private var refreshing = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let enabled = defaults.stringArray(forKey: Self.extrasKey) ?? []
    enabledExtras = Set(ToolKind.optionalTools.filter { enabled.contains($0.rawValue) })
  }

  var visibleTools: [ToolKind] {
    ToolKind.allCases.filter { !ToolKind.optionalTools.contains($0) || enabledExtras.contains($0) }
  }

  func setExtra(_ kind: ToolKind, visible: Bool, remember: Bool = true) {
    guard ToolKind.optionalTools.contains(kind) else { return }
    if visible {
      enabledExtras.insert(kind)
    } else {
      if selection == .tool(kind) { showDisks() }
      enabledExtras.remove(kind)
    }
    if remember {
      var saved = Set(defaults.stringArray(forKey: Self.extrasKey) ?? [])
      if visible { saved.insert(kind.rawValue) } else { saved.remove(kind.rawValue) }
      defaults.set(saved.sorted(), forKey: Self.extrasKey)
    }
  }

  var active: ScanModel? {
    guard selection == .disks, let id = displayedScan else { return nil }
    return scans.first { $0.id == id }
  }

  func showDisks() {
    displayedScan = nil
    selection = .disks
  }

  func show(_ run: ScanModel) {
    guard scans.contains(where: { $0.id == run.id }) else { return }
    displayedScan = run.id
    selection = .disks
  }

  func refresh() async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    volumes = await Task.detached(priority: .utility) { Volume.mounted() }.value
    await active?.refreshVisibleItems()
    for scan in scans where !scan.isCloud {
      if let latest = volumes.first(where: { $0.id == scan.root.path }) {
        let changed = scan.volume?.used != latest.used
        scan.volume = latest
        if changed && scan.showHidden && !scan.busy { scan.load(keepSelection: true) }
      }
    }
  }

  // Finder may deliver one URL per event even for a multi-item drop on the Dock.
  func receiveFile(_ url: URL) {
    if !SoftwareKind.accepts(url) { start(url); return }
    incoming.append(url)
    opening?.cancel()
    opening = Task {
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      let batch = incoming
      incoming = []
      let trash = batch.filter { $0.pathComponents.contains(".Trash") || $0.pathComponents.contains(".Trashes") }
      if reminders.enabled && trash.count == batch.count {
        reminders.offer(trash)
      } else {
        receive(batch)
      }
    }
  }

  func drop(_ urls: [URL]) {
    if case .tool(let kind) = selection, kind.acceptsFolders { tools.model(kind).addFolders(urls) }
    else if selection == .visibility { visibility.add(urls) }
    else { receive(urls) }
  }

  func receive(_ urls: [URL]) {
    let local = urls.filter(\.isFileURL)
    let bundles = local.filter(SoftwareKind.accepts)
    for url in local where !SoftwareKind.accepts(url) { start(url) }
    if !bundles.isEmpty {
      selection = .uninstall
      uninstall.open(bundles)
    }
  }

  func start(_ root: URL, rescan: Bool = false) {
    guard root.isFileURL else { return }
    let url = root.standardizedFileURL.resolvingSymlinksInPath()
    if let run = scans.first(where: { !$0.isCloud && $0.root.path == url.path }) {
      show(run)
      if rescan || run.failure != nil { run.rescan() }
      return
    }
    let run = ScanModel(root: url, volume: volumes.first { $0.id == url.path })
    scans.append(run)
    show(run)
  }

  func startCloud(_ account: CloudAccount) {
    if let run = scans.first(where: { $0.account == account }) {
      show(run)
      if run.failure != nil { run.rescan() }
      return
    }
    let run = ScanModel(root: URL(string: "cloud:///")!, volume: nil, account: account)
    scans.append(run)
    show(run)
  }

  func choose() { SystemAction.chooseFolders().forEach { start($0) } }

  func close(_ run: ScanModel) {
    guard !run.busy else { return }
    run.close()
    scans.removeAll { $0.id == run.id }
    if displayedScan == run.id { displayedScan = nil }
  }

  func pin(_ path: String) {
    if favorites.contains(path) {
      favorites.removeAll { $0 == path }
    } else {
      favorites.append(path)
    }
    UserDefaults.standard.set(favorites, forKey: "pinnedFolders")
  }
}
