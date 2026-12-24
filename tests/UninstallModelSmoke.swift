import Foundation

extension NativeSmoke {
  @MainActor static func testUninstall(_ root: URL) async throws {
    let fs = FileManager.default
    let id = "test.tidybay.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: id)!
    defer { defaults.removePersistentDomain(forName: id) }
    let model = UninstallModel(defaults: defaults)
    let settings = TrashReminders(defaults: defaults)
    precondition(!settings.enabled && model.protectApple && model.protectRunning)
    let one = root.appendingPathComponent("One.app")
    let two = root.appendingPathComponent("Two.app")
    let plugin = root.appendingPathComponent("Audio.vst3")
    let widget = root.appendingPathComponent("Legacy.wdgt")
    for (i, url) in [one, two, plugin, widget].enumerated() {
      let info = url.appendingPathComponent("Contents/Info.plist")
      try fs.createDirectory(
        at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
      let values = [
        "CFBundleName": url.deletingPathExtension().lastPathComponent,
        "CFBundleIdentifier": "\(id).\(i)",
      ]
      let bytes = try PropertyListSerialization.data(
        fromPropertyList: values, format: .xml, options: 0)
      try bytes.write(to: info)
    }
    model.refresh()
    try await waitFor("读取已安装软件清单") { !model.loading }
    precondition(!model.catalog.apps.isEmpty && model.errors.isEmpty)
    model.kind = .app
    model.query = "com.apple."
    precondition(
      model.visible.allSatisfy {
        $0.identifier.lowercased().contains("com.apple.")
          || $0.path.lowercased().contains("com.apple.")
      })
    model.showProtected = false
    precondition(model.visible.allSatisfy { model.reason($0) == nil })
    model.open([one])
    model.open([two])
    model.open([plugin])
    model.open([widget])
    model.open([one, two])
    try await waitFor("快速切换与多选") { !model.inspecting }
    guard let preview = model.preview else { throw DiskError(message: model.errors.description) }
    precondition(preview.apps.map(\.path) == [one.path, two.path] && preview.items.count == 2)
    precondition(model.selected.count == 2 && !model.confirming)
    let target = preview.apps[0]
    model.protect(target)
    try await waitFor("自定义保护") { !model.inspecting }
    precondition(model.selected.count == 1 && model.selected.first?.path == two.path)
    let restored = UninstallModel(defaults: defaults)
    precondition(restored.reason(target) != nil)
    model.unprotect(target.key)
    try await waitFor("解除自定义保护") { !model.inspecting }
    precondition(model.selected.count == 2)
    model.clear()
    precondition(model.preview == nil && model.checked.isEmpty && model.paths.isEmpty)
    let workspace = Workspace()
    workspace.receive([plugin])
    try await waitFor("插件拖入") { !workspace.uninstall.inspecting }
    precondition(
      workspace.selection == .uninstall && workspace.uninstall.preview?.apps.first?.kind == .plugin)
    workspace.receiveFile(widget)
    try await waitFor("小组件打开") { workspace.uninstall.preview?.apps.first?.kind == .widget }
    workspace.receiveFile(one)
    workspace.receiveFile(two)
    try await waitFor("访达批量打开") { workspace.uninstall.preview?.apps.count == 2 }
    workspace.receive([root])
    guard let active = workspace.active else { throw DiskError(message: "普通文件夹未进入磁盘扫描") }
    workspace.close(active)
    workspace.uninstall.clear()
    print(
      "Uninstaller model, inventory, filtering, protection, selection cancellation and routing passed"
    )

    // Synthetic directory only. Never enable a login item or watch the real Trash.
    let directory = root.appendingPathComponent("Watch")
    try fs.createDirectory(at: directory, withIntermediateDirectories: false)
    try fs.moveItem(at: one, to: directory.appendingPathComponent("Existing.app"))
    var events: [URL] = []
    var ready = false
    let monitor = TrashMonitor(
      changed: { urls in events += urls },
      status: { warning in
        precondition(warning == nil)
        ready = true
      })
    monitor.update([directory])
    try await waitFor("建立模拟提醒目录基线") { ready }
    try fs.moveItem(
      at: directory.appendingPathComponent("Existing.app"),
      to: directory.appendingPathComponent("Renamed.app"))
    try Data().write(to: directory.appendingPathComponent("Not An App.txt"))
    try fs.createSymbolicLink(
      at: directory.appendingPathComponent("Alias.app"), withDestinationURL: two)
    try fs.moveItem(at: two, to: directory.appendingPathComponent("New.app"))
    try await waitFor("检测新移入的应用") { !events.isEmpty }
    precondition(events.map(\.lastPathComponent) == ["New.app"])
    monitor.update([])
    print("Trash reminder baseline, renames, ordinary files, symlinks and new app detection passed")
  }
}
