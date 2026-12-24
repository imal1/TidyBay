import AppKit
import Foundation

extension NativeSmoke {
  @MainActor static func maintenance() async throws {
    let fs = FileManager.default
    guard let test = ProcessInfo.processInfo.environment["TIDYBAY_TEST_HOME"],
      test == ProcessInfo.processInfo.environment["HOME"],
      test.contains("/target/maintenance-test.")
    else { throw DiskError(message: "缺少独立测试位置") }
    let home = URL(fileURLWithPath: test)
    let library = home.appendingPathComponent("Library")
    let cache = library.appendingPathComponent("Caches/TidyBay-Test-\(UUID())")
    let browser = library.appendingPathComponent("Application Support/Google/Chrome/Default/Cache")
    try fs.createDirectory(at: cache, withIntermediateDirectories: true)
    try fs.createDirectory(at: browser, withIntermediateDirectories: true)
    for index in 0..<105 {
      try Data(repeating: 42, count: 8000 + index).write(
        to: cache.appendingPathComponent("entry-\(index)"))
    }
    try Data(repeating: 20, count: 5000).write(to: browser.appendingPathComponent("test-cache"))
    try Data("sensitive".utf8).write(
      to: browser.deletingLastPathComponent().appendingPathComponent("Login Data"))
    let model = CacheModel()
    model.scan(CacheOptions(system: false))
    try await waitFor("测试目录缓存扫描") { !model.busy }
    guard let report = model.report, report.count == 106,
      report.groups.allSatisfy({ $0.path.hasPrefix(library.path + "/") }),
      let group = report.groups.first(where: { $0.path == cache.path })
    else { throw DiskError(message: "测试扫描结果不符合预期，未执行任何清理。") }
    precondition(model.selectedCount == 0 && group.count == 105)
    model.query = cache.lastPathComponent
    model.selectVisible(true)
    precondition(model.selectedCount == 105 && model.selectedBytes == group.bytes)
    let page = try await model.files(group, offset: 100)
    precondition(page.count == 5 && page[0].id == 100)
    model.choose(group, file: page[0], false)
    precondition(model.selectedCount == 104 && model.selectedBytes == group.bytes - page[0].bytes)
    precondition(model.filteredSelectionCount == 0)
    model.query = "no results"
    precondition(model.visible.isEmpty && model.chosen.count == 1)
    precondition(model.filteredSelectionCount == 104)
    model.deselect()
    model.choose(group, file: page[1], true)
    precondition(model.selectedCount == 1 && model.selectedBytes == page[1].bytes)
    print("Cache scope, filtering, group and paged file selection passed")
    // Only an item replaced after the scan is submitted. No test data or
    // personal cache should move to the actual Trash during make test.
    try Data("new contents".utf8).write(to: page[1].url, options: .atomic)
    model.clean()
    try await waitFor("重新验证变动缓存") { !model.busy }
    precondition(model.outcome?.moved == 0 && model.outcome?.skipped == 1)
    precondition(fs.fileExists(atPath: page[1].path))
    model.scan(CacheOptions(system: false))
    model.stop()
    try await waitFor("停止扫描") { !model.busy }
    precondition(model.report?.stopped == true && !model.editable)
    model.release()
    print("Cache stale-file protection and cancellation passed")

    let domain = "local.mac.tidybay.visibility-test." + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
    let options = FinderPreferences(domain: domain)
    let visibility = VisibilityModel(preferences: options)
    visibility.refreshFinder()
    precondition(!visibility.reveal && visibility.showDesktop)
    visibility.apply(.set(.reveal, true), restart: false)
    visibility.apply(.set(.desktop, false), restart: false)
    precondition(options.read(.reveal) && !options.read(.desktop) && !visibility.restarting)
    visibility.apply(.set(.desktop, true), restart: false)
    visibility.apply(.set(.reveal, false), restart: false)
    precondition(!options.read(.reveal) && options.read(.desktop))
    for command in [CacheFlush.dns, CacheFlush.disk] {
      guard let script = NSAppleScript(source: command.script), script.compileAndReturnError(nil)
      else {
        throw DiskError(message: "系统操作脚本未通过语法检查")
      }
    }
    print("Isolated Finder preference round trip and cache flush script syntax passed")

    let file = home.appendingPathComponent("可见 a.txt")
    let dir = home.appendingPathComponent("可见文件夹")
    let dot = home.appendingPathComponent(".dot")
    try fs.createDirectory(at: dir, withIntermediateDirectories: false)
    try Data("test".utf8).write(to: file)
    try Data().write(to: dot)
    let workspace = Workspace()
    workspace.selection = .visibility
    workspace.drop([file, dir, dot, file])
    let view = workspace.visibility
    try await waitFor("显隐文件检查") { !view.busy }
    precondition(
      view.items.count == 3 && view.changeable(true).count == 2 && workspace.scans.isEmpty)
    view.change(true)
    try await waitFor("隐藏项目") { !view.busy }
    precondition(view.result?.changed == 2 && view.errors.isEmpty)
    let hidden = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isHiddenKey])
    precondition(hidden.isHidden == true)
    view.undo()
    try await waitFor("撤销显隐") { !view.busy }
    let shown = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isHiddenKey])
    precondition(
      shown.isHidden == false && view.result?.changed == 2 && fs.fileExists(atPath: dot.path))
    view.removeSelected()
    try await waitFor("只移出列表") { !view.busy }
    precondition(
      view.items.isEmpty && fs.fileExists(atPath: file.path) && fs.fileExists(atPath: dir.path))
    print("Native visibility drop, real hidden flags, dotfiles, undo and list removal passed")
  }
}
