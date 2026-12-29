import AppKit
import SwiftUI

@MainActor
final class ToolLibrary {
  private var models: [ToolKind: ToolModel] = [:]
  private var inventories: [ToolKind: InventoryModel] = [:]

  func model(_ kind: ToolKind) -> ToolModel {
    if let model = models[kind] { return model }
    let model = ToolModel(kind)
    models[kind] = model
    return model
  }

  func inventory(_ kind: ToolKind) -> InventoryModel {
    if let model = inventories[kind] { return model }
    let model = InventoryModel(kind)
    inventories[kind] = model
    return model
  }

  func refresh(_ kind: ToolKind) {
    if kind.inventory { inventory(kind).refresh() } else { model(kind).scan() }
  }

  var performing: Bool { models.values.contains(where: { $0.performing }) }
}

@MainActor
final class ToolModel: ObservableObject {
  let kind: ToolKind
  @Published private(set) var roots: [URL] = []
  @Published private(set) var page: ToolPage?
  @Published private(set) var progress: ToolProgress?
  @Published private(set) var result: ToolOutcome?
  @Published private(set) var scanning = false
  @Published private(set) var performing = false
  @Published private(set) var updating = false
  @Published private(set) var filtering = false
  @Published private(set) var stopping = false
  @Published private(set) var reviewed: ToolPage?
  @Published private(set) var destination: URL?
  @Published var minimum: UInt64 = 0
  @Published var includeHidden = false
  @Published var query = ToolQuery()
  @Published var error: String?
  @Published var reviewing: ToolAction?
  @Published var showBrowserGuide = false
  @Published private(set) var lastAction: ToolAction?
  private var job: UInt64 = 0
  private var observer: Task<Void, Never>?
  private var search: Task<Void, Never>?
  private var serial = 0

  init(_ kind: ToolKind) { self.kind = kind }
  var busy: Bool { scanning || performing }
  var ready: Bool { !busy && !updating && !filtering && reviewing == nil }
  var canScan: Bool { ready && (kind != .duplicates || !roots.isEmpty) }
  var percent: Int { min(progress?.count ?? 0, page?.selected ?? 0) }

  func addFolders(_ files: [URL]) {
    guard ready, kind.acceptsFolders else { return }
    var next = roots
    for path in files where path.isFileURL {
      let url = path.standardizedFileURL.resolvingSymlinksInPath()
      guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
        continue
      }
      if kind == .messenger
        && !["xwechat_files", "WeChat Files", "QQ"].contains(url.lastPathComponent)
      {
        error = "请选择 xwechat_files、WeChat Files 或 QQ 文件夹。"
        continue
      }
      if !next.contains(url) { next.append(url) }
    }
    if next != roots {
      close()
      roots = next
    }
  }

  func chooseFolders() {
    guard ready else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.prompt = "添加"
    panel.title = kind == .messenger ? "选择 xwechat_files、WeChat Files 或 QQ 文件夹" : "添加扫描位置"
    if panel.runModal() == .OK { addFolders(panel.urls) }
  }
  func removeFolder(_ url: URL) {
    guard ready else { return }
    close()
    roots.removeAll { $0 == url }
  }
  func prefer(_ url: URL) {
    guard ready, let i = roots.firstIndex(of: url) else { return }
    close()
    roots.remove(at: i)
    roots.insert(url, at: 0)
  }

  func close() {
    guard !busy && reviewing == nil else { return }
    releaseIndex()
    page = nil
    result = nil
    query = ToolQuery()
    lastAction = nil
    destination = nil
  }
  private func releaseIndex() {
    observer?.cancel()
    search?.cancel()
    serial += 1
    filtering = false
    updating = false
    progress = nil
    let current = job
    job = 0
    if current > 0 {
      // Large directory snapshots can take a while to free. Never drop them on the UI thread.
      Task { let _: Bool? = try? await ToolAPI.background("dismiss", job: current) }
    }
  }

  private func running() -> [String] {
    var active = Set<String>()
    for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
      if let id = app.bundleIdentifier?.lowercased() {
        active.insert(id)
        if id.hasPrefix("com.jetbrains.") { active.insert("com.jetbrains") }
      }
      // These applications have shipped with different bundle identifiers.
      if kind == .ai {
        switch app.bundleURL?.lastPathComponent.lowercased() {
        case "lm studio.app": active.insert("com.lmstudio.lmstudio")
        case "ollama.app": active.insert("com.electron.ollama")
        case "cursor.app": active.insert("com.todesktop.230313mzl4w4u92")
        default: break
        }
      }
      if let components = app.bundleURL?.pathComponents {
        for part in components.indices.dropLast()
        where components[part].lowercased().hasSuffix(".app") {
          let path = NSString.path(withComponents: Array(components.prefix(part + 1)))
          if let id = Bundle(path: path)?.bundleIdentifier { active.insert(id.lowercased()) }
        }
      }
    }
    return Array(active)
  }

  private func watch() {
    progress = nil
    observer?.cancel()
    observer = Task { [weak self, job] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(145)) } catch { return }
        guard self?.job == job else { return }
        self?.progress = try? ToolAPI.call("progress", job: job)
      }
    }
  }

  func scan() {
    guard canScan, !kind.inventory else { return }
    close()
    error = nil
    stopping = false
    do { job = try ToolAPI.call("begin") } catch {
      self.error = error.localizedDescription
      return
    }
    let options: [String: Any] = [
      "tool": kind.rawValue, "roots": roots.map(\.path), "minimum": minimum,
      "running": running(), "hidden": includeHidden, "quiet": DiskAccess.quiet,
    ]
    scanning = true
    watch()
    Task {
      defer {
        observer?.cancel()
        scanning = false
        stopping = false
      }
      do {
        let first: ToolPage = try await ToolAPI.background("scan", job: job, ["options": options])
        if stopping {
          releaseIndex()
          return
        }
        page = first
      } catch {
        if !stopping { self.error = error.localizedDescription }
        releaseIndex()
      }
    }
  }

  func stop() {
    guard busy else { return }
    stopping = true
    let _: Bool? = try? ToolAPI.call("stop", job: job)
  }

  func filter() {
    guard page != nil, !busy, reviewing == nil else { return }
    search?.cancel()
    filtering = true
    search = Task {
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      while updating {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      }
      if !Task.isCancelled {
        filtering = false
        load(0)
      }
    }
  }

  func load(_ offset: Int, change: [String: Any]? = nil) {
    guard ready, page != nil else { return }
    let filter = query
    var fields: [String: Any] = ["query": filter.fields(offset)]
    if let change { fields["change"] = change }
    let action = change == nil ? "page" : "select"
    updating = true
    serial += 1
    Task { [job, serial] in
      defer { if job == self.job && serial == self.serial { updating = false } }
      do {
        let next: ToolPage = try await ToolAPI.background(action, job: job, fields)
        guard job == self.job, serial == self.serial else { return }
        page = next
      } catch { if job == self.job { self.error = error.localizedDescription } }
    }
  }
  func change(_ fields: [String: Any]) {
    guard let page else { return }
    load(page.offset, change: fields)
  }

  func request(_ action: ToolAction) {
    guard ready, (page?.selected ?? 0) > 0 else { return }
    var target: URL?
    if action.requiresTarget {
      let panel = NSOpenPanel()
      panel.title = "选择附件保存位置"
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.canChooseFiles = false
      panel.prompt = "选择位置"
      guard panel.runModal() == .OK, let url = panel.url else { return }
      target = url.standardizedFileURL.resolvingSymlinksInPath()
    }
    review(action, target: target)
  }

  func review(_ action: ToolAction, target: URL? = nil) {
    guard ready, let page, page.selected > 0, !action.requiresTarget || target != nil else {
      return
    }
    search?.cancel()
    reviewed = nil
    destination = target
    reviewing = action
    reviewPage(0)
  }

  func reviewPage(_ offset: Int) {
    guard reviewing != nil, !busy else { return }
    serial += 1
    reviewed = nil
    Task { [job, serial] in
      do {
        let next: ToolPage = try await ToolAPI.background(
          "page", job: job, ["query": query.fields(offset, reviewing: true)])
        guard job == self.job, serial == self.serial, reviewing != nil else { return }
        reviewed = next
      } catch {
        if job == self.job {
          reviewing = nil
          self.error = error.localizedDescription
        }
      }
    }
  }

  func perform() {
    guard !busy, let action = reviewing, let review = reviewed, review.revision == page?.revision,
      review.selected > 0
    else { return }
    var op: [String: Any] = ["kind": action.rawValue]
    if action.requiresTarget {
      guard let destination else { return }
      op["destination"] = destination.path
    }
    reviewing = nil
    reviewed = nil
    performing = true
    stopping = false
    lastAction = action
    error = nil
    watch()
    let fields: [String: Any] = [
      "revision": review.revision, "operation": op, "running": running(),
    ]
    Task {
      defer {
        performing = false
        stopping = false
        page = nil
        releaseIndex()
      }
      do {
        result = try await ToolAPI.background("perform", job: job, fields)
      } catch { self.error = error.localizedDescription }
    }
  }
}
