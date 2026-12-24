import AppKit
import SwiftUI

struct CacheSelection {
  var all = false
  var exceptions: [Int: UInt64] = [:]

  func contains(_ id: Int) -> Bool { all != (exceptions[id] != nil) }
  func count(in group: CacheGroup) -> Int {
    all ? group.count - exceptions.count : exceptions.count
  }
  func size(in group: CacheGroup) -> UInt64 {
    let difference = exceptions.values.reduce(0, +)
    return all ? group.bytes - min(difference, group.bytes) : difference
  }

  mutating func set(_ item: CacheFile, selected: Bool) {
    exceptions[item.id] = selected == all ? nil : item.bytes
  }
}

enum CacheSort: String, CaseIterable {
  case size = "占用空间"
  case date = "修改时间"
  case name = "名称"
}

@MainActor
final class CacheModel: ObservableObject {
  @Published private(set) var report: CacheReport?
  @Published private(set) var outcome: CacheOutcome?
  @Published private(set) var progress: CacheProgress?
  @Published private(set) var options = CacheOptions()
  @Published private(set) var selections: [Int: CacheSelection] = [:]
  @Published private(set) var running = Set<String>()
  @Published private(set) var scanning = false
  @Published private(set) var cleaning = false
  @Published private(set) var stopping = false
  @Published private(set) var flushing: CacheFlush?
  @Published var query = ""
  @Published var sort = CacheSort.size
  @Published var message: String?
  @Published var error: String?
  @Published var confirming = false
  @Published var details: CacheGroup?
  @Published var showOptions = false
  @Published var pendingFlush: CacheFlush?
  private var job: UInt64 = 0
  private var observer: Task<Void, Never>?

  var busy: Bool { scanning || cleaning || flushing != nil }
  var editable: Bool { !busy && report?.stopped == false }
  var visible: [CacheGroup] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let groups =
      report?.groups.filter {
        term.isEmpty || $0.title.localizedStandardContains(term)
          || $0.path.localizedStandardContains(term)
          || $0.scope.localizedStandardContains(term)
          || ($0.app?.identifier.localizedStandardContains(term) == true)
      } ?? []
    switch sort {
    case .size: return groups
    case .date: return groups.sorted { $0.modified > $1.modified }
    case .name:
      return groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
  }
  var chosen: [CacheGroup] { report?.groups.filter { selections[$0.id] != nil } ?? [] }
  var selectedBytes: UInt64 {
    chosen.reduce(0) { $0 + (selections[$1.id]?.size(in: $1) ?? 0) }
  }
  var selectedCount: Int {
    chosen.reduce(0) { $0 + (selections[$1.id]?.count(in: $1) ?? 0) }
  }
  var filteredSelectionCount: Int {
    selectedCount - visible.reduce(0) { $0 + (selections[$1.id]?.count(in: $1) ?? 0) }
  }

  func isRunning(_ group: CacheGroup) -> Bool {
    guard let app = group.app else { return false }
    return running.contains(app.identifier.lowercased())
  }

  func syncRunning() {
    var next = Set<String>()
    let active = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
    for app in active {
      if let id = app.bundleIdentifier { next.insert(id.lowercased()) }
      if let bundle = app.bundleURL {
        let parts = bundle.pathComponents
        for part in parts.indices.dropLast() where parts[part].lowercased().hasSuffix(".app") {
          let path = NSString.path(withComponents: Array(parts.prefix(part + 1)))
          if let id = Bundle(path: path)?.bundleIdentifier {
            next.insert(id.lowercased())
          }
        }
      }
    }
    if running == next { return }
    running = next
    guard !busy else { return }
    let locked = chosen.filter(isRunning)
    if !locked.isEmpty {
      confirming = false
      for group in locked { selections.removeValue(forKey: group.id) }
      message = "已取消勾选正在运行的应用。退出应用后可重新选择。"
    }
  }

  func choose(_ group: CacheGroup, _ selected: Bool) {
    guard editable && !isRunning(group) else { return }
    selections[group.id] = selected ? CacheSelection(all: true) : nil
  }
  func choose(_ group: CacheGroup, file: CacheFile, _ selected: Bool) {
    guard editable && !isRunning(group) else { return }
    var value = selections[group.id] ?? CacheSelection()
    value.set(file, selected: selected)
    selections[group.id] = value.count(in: group) > 0 ? value : nil
  }
  func selectVisible(_ selected: Bool) {
    guard editable else { return }
    var next = selections
    for group in visible where !isRunning(group) {
      next[group.id] = selected ? CacheSelection(all: true) : nil
    }
    selections = next
  }
  func deselect() { if !busy { selections = [:] } }

  func files(_ group: CacheGroup, offset: Int) async throws -> [CacheFile] {
    try await MaintenanceAPI.background("files", job: job, ["group": group.id, "offset": offset])
  }

  private func watch() {
    observer?.cancel()
    progress = nil
    observer = Task { [weak self, job] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard self?.job == job else { return }
        self?.progress = try? MaintenanceAPI.call("progress", job: job)
      }
    }
  }

  func release() {
    guard !busy else { return }
    observer?.cancel()
    if job > 0 { let _: Bool? = try? MaintenanceAPI.call("dismiss", job: job) }
    job = 0
    report = nil
    progress = nil
    details = nil
    confirming = false
    selections = [:]
  }

  func scan(_ choices: CacheOptions? = nil) {
    guard !busy else { return }
    if let choices { options = choices }
    guard options.valid else {
      error = "请选择至少一类缓存"
      return
    }
    release()
    outcome = nil
    message = nil
    error = nil
    query = ""
    stopping = false
    do { job = try MaintenanceAPI.call("begin") } catch {
      self.error = error.localizedDescription
      return
    }
    scanning = true
    watch()
    Task {
      defer {
        observer?.cancel()
        scanning = false
        stopping = false
        syncRunning()
      }
      do {
        let result: CacheReport = try await MaintenanceAPI.background(
          "scan", job: job, ["filter": options.fields])
        report = result
      } catch { self.error = error.localizedDescription }
    }
  }

  func stop() {
    guard scanning || cleaning else { return }
    stopping = true
    let _: Bool? = try? MaintenanceAPI.call("stop", job: job)
  }

  func clean() {
    guard editable && selectedCount > 0 else { return }
    let before = selectedCount
    syncRunning()
    guard selectedCount == before else { return }
    let choices: [[String: Any]] = chosen.compactMap { group in
      guard let selection = selections[group.id] else { return nil }
      return [
        "group": group.id, "all": selection.all, "exceptions": Array(selection.exceptions.keys),
      ]
    }
    cleaning = true
    confirming = false
    stopping = false
    error = nil
    message = nil
    watch()
    Task {
      defer {
        cleaning = false
        stopping = false
        release()
      }
      do {
        outcome = try await MaintenanceAPI.background(
          "clean", job: job,
          ["choices": choices, "running": Array(running)])
      } catch { self.error = error.localizedDescription }
    }
  }

  func flush(_ kind: CacheFlush) {
    guard !busy else { return }
    flushing = kind
    message = nil
    error = nil
    Task {
      defer { flushing = nil }
      do {
        try await Task.detached(priority: .userInitiated) { try kind.run() }.value
        message = kind.title + "已完成。"
      } catch { self.error = error.localizedDescription }
    }
  }
}
