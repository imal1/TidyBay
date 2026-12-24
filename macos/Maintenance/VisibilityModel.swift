import AppKit
import SwiftUI

struct VisibilityItem: Identifiable, Decodable {
  let id: Int
  let path: String
  let directory, hidden, dotted: Bool
  let disabled: String?
  var url: URL { URL(fileURLWithPath: path) }
  var label: String { dotted ? "点开头" : (hidden ? "已隐藏" : "可见") }
}

struct VisibilityResult: Decodable {
  let generation: UInt64
  let items: [VisibilityItem]
  let changed, undoCount: Int
  let errors: [String]
}

enum FinderOption: String {
  case reveal = "AppleShowAllFiles"
  case desktop = "CreateDesktop"
  var fallback: Bool { self == .desktop }
}

struct FinderPreferences {
  let domain: String
  init(domain: String = "com.apple.finder") { self.domain = domain }

  func read(_ key: FinderOption) -> Bool {
    let id = domain as CFString
    CFPreferencesAppSynchronize(id)
    let value = CFPreferencesCopyAppValue(key.rawValue as CFString, id)
    if let number = value as? NSNumber { return number.boolValue }
    if let text = value as? NSString { return text.boolValue }
    return key.fallback
  }

  func write(_ key: FinderOption, value: Bool) throws {
    let id = domain as CFString
    let name = key.rawValue as CFString
    let old = CFPreferencesCopyAppValue(name, id)
    guard !CFPreferencesAppValueIsForced(name, id) else { throw DiskError(message: "此设置由系统管理。") }
    CFPreferencesSetAppValue(name, value ? kCFBooleanTrue : kCFBooleanFalse, id)
    guard CFPreferencesAppSynchronize(id), read(key) == value else {
      CFPreferencesSetAppValue(name, old, id)
      CFPreferencesAppSynchronize(id)
      throw DiskError(message: "未能保存访达设置。请检查权限后再试。")
    }
  }
}

enum FinderChange: Identifiable {
  case set(FinderOption, Bool)
  case restart

  var id: String { title }
  var title: String {
    switch self {
    case .set(.reveal, let value): return value ? "显示所有隐藏文件" : "不再显示隐藏文件"
    case .set(.desktop, let value): return value ? "显示桌面图标" : "隐藏桌面图标"
    case .restart: return "重新启动访达"
    }
  }
}

@MainActor
final class VisibilityModel: ObservableObject {
  @Published private(set) var reveal = false
  @Published private(set) var showDesktop = true
  @Published private(set) var result: VisibilityResult?
  @Published private(set) var busy = false
  @Published private(set) var restarting = false
  @Published var selected = Set<Int>()
  @Published var request: FinderChange?
  @Published var note: String?
  @Published var finderNote: String?
  @Published var errors: [String] = []
  private let preferences: FinderPreferences

  init(preferences: FinderPreferences = FinderPreferences()) {
    self.preferences = preferences
  }

  var items: [VisibilityItem] { result?.items ?? [] }
  var chosen: [VisibilityItem] { items.filter { selected.contains($0.id) } }
  func changeable(_ hidden: Bool) -> [Int] {
    chosen.filter { $0.disabled == nil && !$0.dotted && $0.hidden != hidden }.map(\.id)
  }

  func refreshFinder() {
    reveal = preferences.read(.reveal)
    showDesktop = preferences.read(.desktop)
  }

  func apply(_ change: FinderChange, restart: Bool) {
    guard !restarting else { return }
    if case .set(let key, let value) = change {
      do { try preferences.write(key, value: value) } catch {
        errors = [error.localizedDescription]
        refreshFinder()
        return
      }
      refreshFinder()
      finderNote = "设置已保存。若未生效，请重新启动访达。"
    }
    guard restart else { return }
    restarting = true
    Task {
      defer {
        restarting = false
        refreshFinder()
      }
      do {
        try await Self.restartFinder()
        finderNote = "访达已重新启动。"
      } catch { errors = [error.localizedDescription] }
    }
  }

  private static func restartFinder() async throws {
    let id = "com.apple.finder"
    if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
      guard finder.terminate() else { throw DiskError(message: "访达未能正常退出，请稍后再试。") }
      for _ in 0..<50 {
        if finder.isTerminated { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      guard finder.isTerminated else { throw DiskError(message: "访达未退出，请等待当前文件操作完成。") }
    }
    if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
        throw DiskError(message: "找不到访达。")
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = false
      _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
  }

  func choose() {
    guard !busy else { return }
    let panel = NSOpenPanel()
    panel.title = "选择要管理的文件或文件夹"
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.showsHiddenFiles = true
    panel.resolvesAliases = false
    panel.prompt = "加入列表"
    if panel.runModal() == .OK { add(panel.urls) }
  }

  func add(_ urls: [URL]) {
    let added = urls.filter(\.isFileURL).map { $0.standardizedFileURL.path }
    guard !added.isEmpty else { return }
    inspect(items.map(\.path) + added, selectedPaths: Set(added))
  }

  func removeSelected() {
    inspect(items.filter { !selected.contains($0.id) }.map(\.path), selectedPaths: [])
  }

  func refresh() {
    refreshFinder()
    if !items.isEmpty { inspect(items.map(\.path), selectedPaths: Set(chosen.map(\.path))) }
  }

  private func inspect(_ paths: [String], selectedPaths: Set<String>) {
    guard !busy else { return }
    busy = true
    note = nil
    errors = []
    Task {
      defer { busy = false }
      do {
        let next: VisibilityResult = try await MaintenanceAPI.background(
          "inspect", ["paths": paths])
        result = next
        selected = Set(next.items.filter { selectedPaths.contains($0.path) }.map(\.id))
      } catch { self.errors = [error.localizedDescription] }
    }
  }

  func change(_ hidden: Bool) {
    let ids = changeable(hidden)
    guard !ids.isEmpty else { return }
    perform("visibility", fields: ["ids": ids, "hidden": hidden], verb: hidden ? "隐藏" : "显示")
  }

  func undo() { perform("undoVisibility", fields: [:], verb: "还原") }

  private func perform(_ action: String, fields: [String: Any], verb: String) {
    guard !busy, let generation = result?.generation else { return }
    busy = true
    errors = []
    note = nil
    Task {
      defer { busy = false }
      do {
        let next: VisibilityResult = try await MaintenanceAPI.background(
          action, job: generation, fields)
        result = next
        errors = next.errors
        if next.changed > 0 { note = "已\(verb) \(next.changed) 项" }
      } catch { self.errors = [error.localizedDescription] }
    }
  }
}
