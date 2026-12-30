import SwiftUI

enum Destination: Hashable {
  case overview, disks, uninstall, caches, visibility
  case tool(ToolKind)

  var sidebarKey: String? {
    switch self {
    case .caches: return "caches"
    case .visibility: return "visibility"
    case .tool(let kind): return kind.rawValue
    case .overview, .disks, .uninstall: return nil
    }
  }
}

@MainActor
final class Workspace: ObservableObject {
  @Published var selection: Destination? = .disks
  @Published var mainWindowOpen = false
  @Published var sidebarVisible = true
  @Published var showPermissions = false
  @Published var volumes: [Volume] = []
  var startupVolume: Volume? { volumes.first { $0.id == "/" } }
  @Published var scans: [ScanModel] = []
  @Published private(set) var displayedScan: UUID?
  @Published private var hiddenTools: Set<String>
  private let defaults: UserDefaults
  private static let hiddenToolsKey = "sidebar.hiddenTools"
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
  private var handledLaunch = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    hiddenTools = Self.savedHiddenTools(defaults)
  }

  private static func savedHiddenTools(_ defaults: UserDefaults) -> Set<String> {
    if let saved = defaults.stringArray(forKey: hiddenToolsKey) { return Set(saved) }
    // Older versions only stored opt-ins for the four initially hidden tools.
    let enabled = defaults.stringArray(forKey: "sidebar.enabledExtras") ?? []
    return Set(ToolKind.optionalTools.map(\.rawValue)).subtracting(enabled)
  }

  var visibleTools: [ToolKind] {
    ToolKind.allCases.filter { isVisible(.tool($0)) }
  }

  func isVisible(_ destination: Destination) -> Bool {
    guard let key = destination.sidebarKey else { return true }
    return !hiddenTools.contains(key)
  }

  func setVisible(_ destination: Destination, _ visible: Bool, remember: Bool = true) {
    guard let key = destination.sidebarKey else { return }
    if !visible && selection == destination { showDisks() }
    if visible { hiddenTools.remove(key) } else { hiddenTools.insert(key) }
    if remember {
      // A temporary --tool override must not leak into other preference changes.
      var saved = Self.savedHiddenTools(defaults)
      if visible { saved.remove(key) } else { saved.insert(key) }
      defaults.set(saved.sorted(), forKey: Self.hiddenToolsKey)
    }
  }

  // Only an untargeted first launch may stay in the menu bar without a window.
  @discardableResult
  func handleLaunch(_ arguments: [String]) -> Bool {
    guard !handledLaunch else { return true }
    handledLaunch = true
    var destination: Destination?
    if arguments.contains("--caches") { destination = .caches }
    if arguments.contains("--visibility") { destination = .visibility }
    if arguments.contains("--uninstall") { destination = .uninstall }
    if let i = arguments.firstIndex(of: "--tool"), arguments.indices.contains(i + 1),
      let kind = ToolKind(rawValue: arguments[i + 1])
    {
      destination = .tool(kind)
    }
    if let destination {
      setVisible(destination, true, remember: false)
      selection = destination
    }
    if let i = arguments.firstIndex(of: "--scan"), arguments.indices.contains(i + 1) {
      start(URL(fileURLWithPath: arguments[i + 1]))
      return true
    }
    return destination != nil || !scans.isEmpty || !incoming.isEmpty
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

  func refresh(capacityOnly: Bool = false) async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    volumes = await Task.detached(priority: .utility) { Volume.mounted() }.value
    guard !capacityOnly else { return }
    await active?.refreshVisibleItems()
    for scan in scans {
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
    if let run = scans.first(where: { $0.root.path == url.path }) {
      show(run)
      if rescan || run.failure != nil { run.rescan() }
      return
    }
    let run = ScanModel(root: url, volume: volumes.first { $0.id == url.path })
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
