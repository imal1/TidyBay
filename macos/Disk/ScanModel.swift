import SwiftUI

struct Location: Equatable {
  var folder = 0
  var offset = 0
  var search = ""
  var largest = false
  var groupOffset: Int?
}

@MainActor
final class ScanModel: ObservableObject, Identifiable {
  let id = UUID()
  let root: URL
  let name: String
  let account: CloudAccount?
  var isCloud: Bool { account != nil }
  @Published var volume: Volume?
  @Published var status: ScanStatus?
  @Published var page: DiskPage?
  @Published var location = Location()
  @Published var metric: Metric = .allocated
  @Published var collection = CollectionState()
  @Published var selected: DiskItem?
  @Published var pointed: DiskItem?
  @Published var previewURL: URL?
  @Published var error: String?
  @Published var failure: String?
  @Published var showCollector = false
  @Published var showSpace = false
  @Published var showIssues = false
  @Published var confirmAdmin = false
  @Published var remaining: Int?
  @Published var executing = false
  @Published var stale = Set<Int>()
  @Published private(set) var back: [Location] = []
  @Published private(set) var forward: [Location] = []
  private var job: UInt64 = 0
  private var watcher, loader, countdown: Task<Void, Never>?
  private var revision = 0

  init(root: URL, volume: Volume?, account: CloudAccount? = nil) {
    self.account = account
    self.root = root
    self.volume = volume
    self.name =
      account?.name ?? volume?.name ?? (root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent)
    rescan()
  }

  var scanning: Bool { status?.done != true && failure == nil }
  var target: DiskItem? { pointed ?? selected }
  var busy: Bool { remaining != nil || executing }
  var hasFilter: Bool { location.largest || !location.search.isEmpty || location.groupOffset != nil }
  var showHidden: Bool { volume != nil && location.folder == 0 && metric == .allocated }

  func close() {
    watcher?.cancel()
    loader?.cancel()
    countdown?.cancel()
    revision += 1
    if job > 0 {
      let _: Bool? = try? DiskAPI.call("forget", job: job)
      job = 0
    }
  }

  func rescan(administrator: Bool = false) {
    guard !busy else { return }
    close()
    status = nil
    page = nil
    failure = nil
    pointed = nil
    selected = nil
    stale.removeAll()
    collection = CollectionState()
    back = []
    forward = []
    location = Location()
    do {
      if let account {
        job = try DiskAPI.call("cloud", ["profile": ["name": account.name, "type": account.type]])
      } else {
        job = try DiskAPI.call("start", ["path": root.path, "administrator": administrator, "quiet": DiskAccess.quiet])
      }
    } catch {
      failure = error.localizedDescription
      return
    }
    watcher = Task { [weak self, job] in
      do {
        while !Task.isCancelled {
          let value = try await DiskAPI.nextStatus(job: job)
          guard !Task.isCancelled, self?.job == job else { return }
          self?.status = value
          if value.done {
            self?.failure = value.failure
            if value.failure == nil { self?.load() }
            return
          }
        }
      } catch is CancellationError {
        return
      } catch {
        if self?.job == job { self?.failure = error.localizedDescription }
      }
    }
  }

  func load(debounce: Bool = false, keepSelection: Bool = false) {
    guard status?.done == true && failure == nil else { return }
    loader?.cancel()
    revision += 1
    let version = revision
    let used = showHidden ? volume?.used : nil
    let here = location
    let mode = metric
    if !keepSelection {
      selected = nil
      pointed = nil
    }
    loader = Task { [weak self, job] in
      do {
        if debounce { try await Task.sleep(for: .milliseconds(180)) }
        try Task.checkCancellation()
        let value: DiskPage = try await Task.detached(priority: .userInitiated) {
          var request: [String: Any] = [
            "folder": here.folder, "offset": here.offset, "search": here.search,
            "largest": here.largest, "metric": mode.rawValue,
          ]
          if let used { request["volumeUsed"] = used }
          return try DiskAPI.call("view", job: job, ["request": request])
        }.value
        guard !Task.isCancelled, self?.revision == version else { return }
        self?.page = value
      } catch is CancellationError {
        return
      } catch {
        if self?.revision == version { self?.error = error.localizedDescription }
      }
    }
  }

  func refreshVisibleItems() async {
    guard !isCloud, !busy, let page else { return }
    let key = job
    let ids = page.rows.map(\.id)
    guard
      let changed: [Int] = try? await Task.detached(
        priority: .utility,
        operation: {
          try DiskAPI.call("stale", job: key, ["ids": ids]) as [Int]
        }
      ).value, job == key
    else { return }
    stale.subtract(ids)
    stale.formUnion(changed)
  }

  func navigate(_ next: Location) {
    guard next != location else { return }
    back.append(location)
    forward.removeAll()
    location = next
    load()
  }

  func history(previous: Bool) {
    if previous, let entry = back.popLast() {
      forward.append(location)
      location = entry
    } else if !previous, let entry = forward.popLast() {
      back.append(location)
      location = entry
    } else {
      return
    }
    load()
  }

  func up() {
    if hasFilter {
      navigate(Location(folder: location.folder))
    } else if let folder = page?.folder, folder.id != 0 {
      navigate(Location(folder: folder.parent))
    }
  }

  func search(_ text: String) {
    location.search = text
    location.groupOffset = nil
    location.offset = 0
    load(debounce: true)
  }

  func step(_ amount: Int) {
    guard let rows = page?.rows, !rows.isEmpty else { return }
    let index = rows.firstIndex(where: { $0.id == selected?.id }) ?? (amount < 0 ? rows.count : -1)
    pointed = nil
    selected = rows[min(rows.count - 1, max(0, index + amount))]
  }

  func openGroup(_ arc: ArcSlice) {
    navigate(Location(folder: arc.folder, offset: arc.offset, groupOffset: arc.offset))
  }

  func open(_ item: DiskItem, package: Bool = false) {
    if !isCloud && NSEvent.modifierFlags.contains(.command) {
      reveal(item)
    } else if item.canEnter && (!item.package || package) {
      navigate(Location(folder: item.id))
    } else {
      selected = item
      if item.isDirectory && item.incomplete { showIssues = true }
    }
  }

  func verified(_ item: DiskItem) -> Bool {
    do {
      return try DiskAPI.call("verify", job: job, ["id": item.id])
    } catch {
      stale.insert(item.id)
      self.error = error.localizedDescription
      return false
    }
  }

  func preview(_ item: DiskItem) {
    guard !isCloud, verified(item) else { return }
    previewURL = previewURL == item.url ? nil : item.url
  }

  func reveal(_ item: DiskItem) {
    if !isCloud && verified(item) { SystemAction.reveal(item) }
  }

  func contains(_ item: DiskItem) -> Bool {
    collection.items.contains { $0.id == item.id }
  }

  func toggle(_ item: DiskItem) {
    guard !busy else { return }
    do {
      collection = try DiskAPI.call("toggle", job: job, ["id": item.id])
    } catch {
      self.error = error.localizedDescription
    }
  }

  func clear() {
    guard !busy else { return }
    do { collection = try DiskAPI.call("clear", job: job) } catch { self.error = error.localizedDescription }
  }

  func cancelCleanup() {
    guard !executing else { return }
    countdown?.cancel()
    remaining = nil
    let _: CollectionState? = try? DiskAPI.call("cancel", job: job)
  }

  func beginCleanup(permanent: Bool, confirmation: String) {
    guard !busy else { return }
    do {
      let ticket: UInt64 = try DiskAPI.call(
        "prepare", job: job,
        [
          "method": isCloud ? "cloud" : (permanent ? "permanent" : "trash"), "confirmation": confirmation,
        ])
      remaining = 5
      countdown = Task { [weak self, job] in
        do {
          for n in (1...5).reversed() {
            try Task.checkCancellation()
            guard self?.job == job else { return }
            self?.remaining = n
            try await Task.sleep(for: .seconds(1))
          }
          try Task.checkCancellation()
          guard self?.job == job else { return }
          self?.executing = true
          self?.remaining = nil
          let outcome: Outcome = try await Task.detached(priority: .userInitiated) {
            try DiskAPI.call("execute", job: job, ["ticket": ticket])
          }.value
          self?.executing = false
          self?.showCollector = false
          if !outcome.errors.isEmpty { self?.error = outcome.errors.joined(separator: "\n") }
          if !outcome.completed.isEmpty || permanent || self?.isCloud == true { self?.rescan() }
        } catch is CancellationError {
          return
        } catch {
          self?.executing = false
          self?.remaining = nil
          self?.error = error.localizedDescription
        }
      }
    } catch {
      self.error = error.localizedDescription
    }
  }
}
