import AppKit
import SwiftUI

@MainActor
final class UninstallModel: ObservableObject {
  @Published private(set) var catalog = AppCatalog(apps: [], warnings: [])
  @Published private(set) var preview: UninstallPreview?
  @Published private(set) var paths = Set<String>()
  @Published private(set) var loading = false
  @Published private(set) var inspecting = false
  @Published private(set) var busy = false
  @Published private(set) var undoCount = 0
  @Published private(set) var running = Set<String>()
  @Published private(set) var protectedApps: [String: String]
  @Published var query = ""
  @Published var kind: SoftwareKind = .app
  @Published var checked = Set<Int>()
  @Published var message: String?
  @Published var errors: [String] = []
  @Published var showSettings = false
  @Published var confirming = false
  @Published var showProtected: Bool {
    didSet { defaults.set(showProtected, forKey: "uninstall.showProtected") }
  }
  @Published var protectRunning: Bool {
    didSet {
      defaults.set(protectRunning, forKey: "uninstall.protectRunning")
      recheck()
    }
  }
  @Published var protectApple: Bool {
    didSet {
      defaults.set(protectApple, forKey: "uninstall.protectApple")
      recheck()
    }
  }
  private let defaults: UserDefaults
  private var job: UInt64 = 0
  private var listRevision = 0
  private var recentTrash = Set<String>()
  private var lastRemoval = Date.distantPast

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    showProtected = defaults.object(forKey: "uninstall.showProtected") as? Bool ?? true
    protectRunning = defaults.object(forKey: "uninstall.protectRunning") as? Bool ?? true
    protectApple = defaults.object(forKey: "uninstall.protectApple") as? Bool ?? true
    protectedApps = defaults.dictionary(forKey: "uninstall.protected") as? [String: String] ?? [:]
  }

  var visible: [InstalledSoftware] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = catalog.apps.filter {
      $0.kind == kind && (showProtected || reason($0) == nil)
        && (term.isEmpty || $0.name.localizedStandardContains(term)
          || $0.identifier.localizedStandardContains(term)
          || $0.path.localizedStandardContains(term))
    }
    // Keep removable applications visible above the built-in system catalog.
    return matches.filter { $0.locked == nil } + matches.filter { $0.locked != nil }
  }

  var selected: [UninstallItem] {
    preview?.items.filter { checked.contains($0.id) && $0.disabled == nil } ?? []
  }
  var total: UInt64 { selected.reduce(0) { $0 + $1.bytes } }
  var selectedApps: [InstalledSoftware] {
    guard let preview else { return [] }
    let owners = Set(selected.map(\.owner))
    return preview.apps.indices.filter { owners.contains($0) }.map { preview.apps[$0] }
  }
  var suggested: Set<Int> { Set(preview?.items.filter(\.suggested).map(\.id) ?? []) }
  var selectable: Set<Int> { Set(preview?.items.filter { $0.disabled == nil }.map(\.id) ?? []) }

  func isRunning(_ app: InstalledSoftware) -> Bool {
    running.contains(app.key) || running.contains(app.path)
      || running.contains { $0.hasPrefix(app.path + "/") }
  }

  func reason(_ app: InstalledSoftware) -> String? {
    if let locked = app.locked { return locked }
    if protectedApps[app.key] != nil { return "已加入保护列表" }
    if protectApple && app.key.hasPrefix("com.apple.") { return "已保护 Apple 应用" }
    if protectRunning && isRunning(app) { return "正在运行，请先退出" }
    return nil
  }

  func protect(_ app: InstalledSoftware) {
    guard !busy, app.locked == nil else { return }
    protectedApps[app.key] = app.name
    saveProtection()
  }

  func unprotect(_ key: String) {
    guard !busy else { return }
    protectedApps.removeValue(forKey: key)
    saveProtection()
  }

  private func saveProtection() {
    defaults.set(protectedApps, forKey: "uninstall.protected")
    recheck()
  }

  private static func runningKeys() -> Set<String> {
    var keys = Set<String>()
    for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
      if let id = app.bundleIdentifier { keys.insert(id.lowercased()) }
      if let path = app.bundleURL?.path { keys.insert(path) }
    }
    return keys
  }

  func refreshRunning() {
    let next = Self.runningKeys()
    if next == running { return }
    let old = preview?.apps.map { reason($0) }
    running = next
    if old != preview?.apps.map({ reason($0) }) { recheck() }
  }

  func requestQuit(_ app: InstalledSoftware) {
    guard app.locked == nil, !busy else { return }
    let active = NSWorkspace.shared.runningApplications.filter {
      $0.bundleURL?.path == app.path || $0.bundleIdentifier?.lowercased() == app.key
    }
    if active.isEmpty || !active.allSatisfy({ $0.terminate() }) {
      errors = ["请手动退出 \(app.name) 后重新查找。"]
    } else {
      message = "已请求退出 \(app.name)，请保存未完成的工作。"
    }
  }

  private var policy: [String: Any] {
    [
      "protected": Array(protectedApps.keys), "running": Array(running),
      "protectApple": protectApple, "protectRunning": protectRunning,
      "quiet": DiskAccess.quiet,
    ]
  }

  func refresh() {
    refreshRunning()
    listRevision += 1
    let revision = listRevision
    loading = true
    Task {
      defer { if revision == listRevision { loading = false } }
      do {
        let result: AppCatalog = try await UninstallAPI.background("list")
        if revision == listRevision { catalog = result }
      } catch {
        if revision == listRevision { errors = [error.localizedDescription] }
      }
    }
  }

  func choose() {
    guard !busy else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.treatsFilePackagesAsDirectories = false
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = "查找关联文件"
    panel.message = "选择应用程序、插件或小组件"
    if panel.runModal() == .OK { open(panel.urls) }
  }

  func open(_ urls: [URL]) {
    guard !busy, !urls.isEmpty else { return }
    guard urls.allSatisfy(SoftwareKind.accepts) else {
      errors = ["请选择应用、独立插件或小组件。"]
      return
    }
    query = ""
    if let first = urls.first {
      switch first.pathExtension.lowercased() {
      case "app": kind = .app
      case "wdgt", "widget": kind = .widget
      default: kind = .plugin
      }
    }
    select(Set(urls.map { $0.standardizedFileURL.path }))
  }

  func clear() {
    guard !busy else { return }
    if job != 0 { let _: Bool? = try? UninstallAPI.call("dismiss", job: job) }
    job = 0
    inspecting = false
    confirming = false
    paths = []
    checked = []
    preview = nil
    errors = []
    message = nil
  }

  func recheck() {
    if !paths.isEmpty { select(paths) }
  }

  func select(_ selection: Set<String>) {
    guard !busy else { return }
    clear()
    guard !selection.isEmpty else { return }
    paths = selection
    running = Self.runningKeys()
    do {
      job = try UninstallAPI.call("begin")
    } catch {
      errors = [error.localizedDescription]
      return
    }
    inspecting = true
    let current = job
    let options = policy
    Task {
      defer { if job == current { inspecting = false } }
      do {
        let result: UninstallPreview = try await UninstallAPI.background(
          "inspect", job: current,
          ["paths": selection.sorted(), "policy": options])
        guard current == job else { return }
        preview = result
        checked = suggested
        refreshRunning()
      } catch {
        if current == job { errors = [error.localizedDescription] }
      }
    }
  }

  func movedHere(_ url: URL) -> Bool {
    Date().timeIntervalSince(lastRemoval) < 8 && recentTrash.contains(url.path)
  }

  func remove() {
    guard !busy, !inspecting, job > 0, !selected.isEmpty else { return }
    running = Self.runningKeys()
    if let reason = selectedApps.compactMap({ self.reason($0) }).first {
      errors = [reason]
      confirming = false
      return
    }
    let ids = selected.map(\.id)
    run("move", fields: ["ids": ids, "policy": policy])
  }

  func undo() {
    guard undoCount > 0, !busy else { return }
    clear()
    run("restore", fields: [:])
  }

  private func run(_ action: String, fields: [String: Any]) {
    busy = true
    confirming = false
    errors = []
    message = nil
    let current = job
    Task {
      do {
        let result: UninstallResult = try await UninstallAPI.background(
          action, job: current, fields)
        busy = false
        clear()
        undoCount = result.undoCount
        if action == "move" {
          recentTrash = Set(result.trashPaths)
          lastRemoval = Date()
        }
        if !result.completed.isEmpty {
          message =
            action == "move"
            ? "已将 \(result.completed.count) 项移到废纸篓" : "已将 \(result.completed.count) 项放回原位置"
        }
        errors = result.errors
      } catch {
        busy = false
        let previous = paths
        clear()
        paths = previous
        errors = [error.localizedDescription]
      }
      refresh()
    }
  }
}
