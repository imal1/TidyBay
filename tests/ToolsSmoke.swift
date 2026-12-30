import AppKit
import Foundation
import SQLite3
import SwiftUI

extension NativeSmoke {
  @MainActor static func tools() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let root = env["TIDYBAY_TEST_HOME"], root == env["HOME"],
      root.contains("/target/maintenance-test."), root.hasSuffix("/tools")
    else { throw DiskError(message: "缺少工具测试目录") }
    let home = URL(fileURLWithPath: root)
    let fs = FileManager.default
    @discardableResult func file(_ relative: String, _ body: String = "sample") throws -> URL {
      let url = home.appendingPathComponent(relative)
      try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(body.utf8).write(to: url)
      return url
    }
    let suite = "TidyBay.Tests.Navigation.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = Workspace(defaults: defaults)
    precondition(workspace.visibleTools == [.duplicates, .leftovers, .startup, .browser, .permissions])
    precondition(workspace.isVisible(.caches) && workspace.isVisible(.visibility))
    defaults.set(["developer", "messenger"], forKey: "sidebar.enabledExtras")
    let migrated = Workspace(defaults: defaults)
    precondition(migrated.isVisible(.tool(.developer)) && migrated.isVisible(.tool(.messenger)))
    precondition(!migrated.isVisible(.tool(.ai)))
    migrated.handleLaunch(["TidyBay", "--tool", "ai"])
    precondition(migrated.selection == .tool(.ai) && migrated.isVisible(.tool(.ai)))
    migrated.setVisible(.tool(.browser), false)
    let restored = Workspace(defaults: defaults)
    precondition(restored.isVisible(.tool(.developer)) && restored.isVisible(.tool(.messenger)))
    precondition(!restored.isVisible(.tool(.ai)) && !restored.isVisible(.tool(.browser)))
    let configurable = [Destination.caches, .visibility] + ToolKind.allCases.map(Destination.tool)
    for destination in configurable {
      restored.setVisible(destination, true)
      restored.selection = destination
      restored.setVisible(destination, false)
      precondition(restored.selection == .disks && !restored.isVisible(destination))
    }
    let hidden = Workspace(defaults: defaults)
    precondition(configurable.allSatisfy { !hidden.isVisible($0) })
    precondition(hidden.handleLaunch(["TidyBay", "--caches"]))
    precondition(hidden.selection == .caches && hidden.isVisible(.caches))
    hidden.selection = .overview
    hidden.handleLaunch(["TidyBay", "--caches"])
    precondition(hidden.selection == .overview)
    precondition(!Workspace(defaults: defaults).isVisible(.caches))
    let launch = Workspace(defaults: defaults)
    precondition(!launch.handleLaunch(["TidyBay"]))
    precondition(launch.handleLaunch(["TidyBay"]))
    for destination in configurable { restored.setVisible(destination, true) }
    let shown = Workspace(defaults: defaults)
    precondition(configurable.allSatisfy { shown.isVisible($0) })
    precondition(shown.visibleTools == ToolKind.allCases)
    print("All sidebar toggles, migration, persistence, temporary launches and reopening passed")

    let drive = Volume(url: URL(fileURLWithPath: "/"), name: "Test", total: 1000,
      free: 180, available: 320, isLocal: true, readOnly: false)
    let unknown = Volume(url: URL(fileURLWithPath: "/Volumes/Test"), name: "Other", total: 0,
      free: 0, available: 0, isLocal: true, readOnly: false)
    shown.volumes = [unknown]
    precondition(shown.startupVolume == nil && MenuBarStatus.usedPercent.summary(unknown) == nil)
    shown.volumes.append(drive)
    precondition(MenuBarStatus.icon.summary(drive) == nil)
    precondition(MenuBarStatus.available.summary(shown.startupVolume) == sizeText(320))
    precondition(MenuBarStatus.usedPercent.summary(drive) == "68%")
    precondition(MenuBarStatus.usedPercent.summary(nil) == nil)
    precondition(AppPlacement.both.showsMenuBar && AppPlacement.menuBarOnly.showsMenuBar)
    precondition(!AppPlacement.dockOnly.showsMenuBar)
    print("Menu bar placement and startup volume summary agree with disk capacity passed")

    let first = try file("Documents/first/example.txt").deletingLastPathComponent()
    let second = try file("Documents/second/example.txt").deletingLastPathComponent()
    workspace.start(first)
    workspace.start(second)
    try await waitFor("两次内联扫描") { workspace.scans.allSatisfy { $0.page != nil } }
    precondition(workspace.selection == .disks && workspace.scans.count == 2)
    let a = workspace.scans[0], b = workspace.scans[1]
    precondition(workspace.active === b)
    workspace.selection = .caches
    workspace.setVisible(.caches, false, remember: false)
    precondition(workspace.selection == .disks)
    precondition(workspace.active == nil && workspace.scans.count == 2)
    workspace.show(a)
    workspace.selection = .tool(.duplicates)
    precondition(workspace.active == nil)
    workspace.start(first)
    precondition(workspace.active === a && workspace.scans.count == 2)
    workspace.close(b)
    precondition(workspace.active === a)
    workspace.close(a)
    workspace.show(a)
    precondition(workspace.active == nil && workspace.selection == .disks && workspace.scans.isEmpty)
    print("In-place disk results, return, reuse and independent closing passed")
    let tools = workspace.tools
    // NavigationSplitView measures the detail at zero width for its minimum
    // size. A tall result pushes sidebar rows above the window controls.
    for kind in ToolKind.allCases {
      let view =
        kind.inventory
        ? AnyView(InventoryView(model: InventoryModel(kind)))
        : AnyView(ToolView(model: ToolModel(kind)))
      let minimum = NSHostingController(rootView: view).sizeThatFits(in: .zero)
      guard minimum.height <= 580 else {
        throw DiskError(message: "\(kind.title) 会把侧栏挤出窗口")
      }
    }
    print(
      "All nine detail views fit the minimum window without pushing the sidebar offscreen passed")
    @MainActor func scan(_ kind: ToolKind) async throws -> ToolModel {
      let model = tools.model(kind)
      model.scan()
      try await waitFor(kind.title) { !model.busy }
      guard let page = model.page, page.rows.allSatisfy({ $0.path.hasPrefix(home.path + "/") })
      else { throw DiskError(message: model.error ?? kind.title + " 未使用测试目录") }
      return model
    }
    @MainActor func select(_ model: ToolModel, _ fields: [String: Any]) async throws {
      model.change(fields)
      try await waitFor("选择项目") { !model.updating }
      if let error = model.error { throw DiskError(message: error) }
    }
    @MainActor func confirm(_ model: ToolModel, _ action: ToolAction, target: URL? = nil)
      async throws
    {
      model.review(action, target: target)
      try await waitFor("核对选择") { model.reviewed != nil || model.error != nil }
      guard let review = model.reviewed,
        review.rows.allSatisfy({ $0.path.hasPrefix(home.path + "/") && $0.checked })
      else {
        throw DiskError(message: model.error ?? "不允许处理测试目录外的数据")
      }
      model.perform()
      try await waitFor("执行操作") { !model.busy }
      if let error = model.error { throw DiskError(message: error) }
    }

    try file("workspace/project/package.json", "{}")
    try file("workspace/project/node_modules/demo/entry.js")
    try file(".npm/_cacache/store")
    let developer = tools.model(.developer)
    workspace.selection = .tool(.developer)
    workspace.drop([home.appendingPathComponent("workspace")])
    precondition(developer.roots.count == 1 && workspace.scans.isEmpty)
    _ = try await scan(.developer)
    precondition(developer.page?.total == 2)
    try await select(developer, ["kind": "visible", "on": true])
    precondition(developer.page?.selected == 1)
    developer.review(.trash)
    try await waitFor("核对开发者选项") { developer.reviewed != nil }
    precondition(developer.reviewed?.rows.first?.title == "_cacache")
    developer.reviewing = nil
    print(
      "Developer tool project drop, dependency markers, cache selection and review cancellation passed"
    )

    try file(".codex/log/test")
    try file(".codex/sessions/preserve.jsonl")
    try file(".lmstudio/models/team/model/demo.gguf")
    let ai = try await scan(.ai)
    precondition(
      ai.page?.total == 2
        && ai.page?.rows.contains(where: { $0.title == "demo.gguf" && $0.manual }) == true)
    precondition(developer.page?.selected == 1)
    print("AI model protection, session exclusion and separate tool state passed")

    let original = try file("first/A.dat", "duplicate")
    let other = try file("second/B.dat", "duplicate")
    let duplicates = tools.model(.duplicates)
    duplicates.addFolders([original.deletingLastPathComponent(), other.deletingLastPathComponent()])
    _ = try await scan(.duplicates)
    precondition(duplicates.page?.groups == 1 && duplicates.page?.rows.first?.path == original.path)
    try await select(duplicates, ["kind": "keep", "id": 1])
    precondition(duplicates.page?.selected == 1 && duplicates.page?.rows.first?.checked == true)
    // No actual Trash operation is needed. The survivor has disappeared.
    try fs.removeItem(at: other)
    try await confirm(duplicates, .trash)
    precondition(duplicates.result?.failed == 1 && fs.fileExists(atPath: original.path))
    print("Duplicate survivor change, selection revision and protected final copy passed")

    let attachment = try file(
      "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_qq_123/nt_data/File/hello.txt"
    )
    try file(
      "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_qq_123/nt_data/nt_db/message.db"
    )
    let messenger = try await scan(.messenger)
    precondition(
      messenger.page?.rows.count == 1 && messenger.page?.rows.first?.path == attachment.path)
    do {
      let dest = home.appendingPathComponent("backup")
      try fs.createDirectory(at: dest, withIntermediateDirectories: true)
      try await select(messenger, ["kind": "visible", "on": true])
      try await confirm(messenger, .export, target: dest)
      let copy = dest.appendingPathComponent("TidyBay 附件/QQ/nt_qq_123/nt_data/File/hello.txt")
      let same = try Data(contentsOf: copy) == Data(contentsOf: attachment)
      precondition(same && messenger.result?.completed == 1)
    }
    print("Messenger attachment scope and database exclusion passed")

    try file("Library/Caches/org.tidybay.fixtureRetired/tmp")
    try file("Library/Preferences/org.tidybay.fixtureRetired.plist")
    let leftovers = try await scan(.leftovers)
    precondition(
      leftovers.page?.rows.contains(where: {
        $0.source == "org.tidybay.fixtureRetired" && $0.manual
      }) == true)
    print("Previously removed app identification and manual preference review passed")

    for i in 0..<105 { try file("Downloads/doc-\(i).pdf") }
    try file("Downloads/partial.crdownload")
    let downloads = try await scan(.downloads)
    guard downloads.page?.total == 105 else { throw DiskError(message: "下载目录不匹配") }
    downloads.load(100)
    try await waitFor("下载分页") { !downloads.updating }
    precondition(downloads.page?.rows.count == 5)
    downloads.query.text = "doc-104"
    downloads.filter()
    precondition(!downloads.ready)
    downloads.change(["kind": "visible", "on": true])
    try await waitFor("过滤下载") { downloads.page?.matches == 1 }
    precondition(downloads.page?.selected == 0)
    try await select(downloads, ["kind": "visible", "on": true])
    precondition(downloads.page?.selected == 1)
    try await confirm(downloads, .sort)
    precondition(
      downloads.result?.completed == 1
        && fs.fileExists(atPath: home.appendingPathComponent("Downloads/文档/doc-104.pdf").path))
    print("Downloads pagination, filtered selection and no-overwrite sort passed")

    try file("Library/Application Support/Firefox/Profiles/qa/places.sqlite")
    try file(
      "Library/Application Support/Firefox/Profiles/qa/storage/default/https+++qa.example/data")
    try file("Library/Application Support/Google/Chrome/Default/Cache/entry")
    let browser = try await scan(.browser)
    precondition(
      browser.page?.total == 2
        && browser.page?.rows.contains(where: { $0.title == "qa.example" && $0.manual }) == true)
    print("Browser per-site inventory and bookmark exclusion passed")

    let id = "org.tidybay.toolsfixture"
    let plist = try file("Applications/Tool Sample.app/Contents/Info.plist")
    try PropertyListSerialization.data(
      fromPropertyList: [
        "CFBundleIdentifier": id, "CFBundleName": "Tool Sample",
        "NSMicrophoneUsageDescription": "Test",
      ], format: .binary, options: 0
    ).write(to: plist)
    let agent = try file("Library/LaunchAgents/\(id).agent.plist")
    try PropertyListSerialization.data(
      fromPropertyList: ["Label": id + ".agent"], format: .binary, options: 0
    ).write(to: agent)
    let rights = tools.inventory(.permissions)
    rights.query = id
    rights.refresh()
    try await waitFor("权限清单") { !rights.loading }
    precondition(
      rights.visible.count == 1 && rights.visible.first?.key == "Privacy_Microphone"
        && rights.visible.first?.enabled == nil)
    precondition(!rights.showRecords && rights.visible.first?.decision == nil)
    print("Application purpose declarations and category search passed")
    let mock = home.appendingPathComponent("mock-privacy.sqlite")
    var db: OpaquePointer?
    guard sqlite3_open(mock.path, &db) == SQLITE_OK else { throw DiskError(message: "测试数据库创建失败") }
    let sql = """
      CREATE TABLE access (client TEXT, client_type INTEGER, service TEXT, auth_value INTEGER);
      INSERT INTO access VALUES
        ('org.tidybay.toolsfixture',0,'kTCCServiceMicrophone',2),
        ('org.tidybay.toolsfixture',0,'kTCCServiceCamera',0),
        ('org.other.app',0,'kTCCServiceCamera',2),
        ('org.tidybay.toolsfixture',1,'kTCCServicePhotos',2);
      """
    let status = sqlite3_exec(db, sql, nil, nil, nil)
    sqlite3_close(db)
    precondition(status == SQLITE_OK)
    let bytes = try Data(contentsOf: mock)
    let base = SystemInventory(entries: rights.visible, warnings: [])
    let apps = [
      PrivacyRecords.App(
        name: "Tool Sample",
        path: plist.deletingLastPathComponent().deletingLastPathComponent().path, identifier: id)
    ]
    let read = PrivacyRecords.augment(base, apps: apps, files: [mock])
    let after = try Data(contentsOf: mock)
    precondition(read.warnings.isEmpty && bytes == after && read.entries.count == 2)
    precondition(read.entries.first(where: { $0.category == "麦克风" })?.decision == "记录允许")
    precondition(read.entries.first(where: { $0.category == "摄像头" })?.decision == "记录拒绝")
    let missing = home.appendingPathComponent("no-access.sqlite")
    let fallback = PrivacyRecords.augment(base, apps: apps, files: [missing])
    precondition(
      fallback.warnings.count == 1 && fallback.entries[0].decision == nil
        && !fs.fileExists(atPath: missing.path))
    print(
      "Opt-in privacy records, read-only fixture, missing database fallback and client filtering passed"
    )
    let startup = tools.inventory(.startup)
    startup.query = id
    startup.refresh()
    try await waitFor("启动项清单") { !startup.loading }
    precondition(
      startup.visible.first?.owner == "Tool Sample"
        && startup.visible.first?.category == "LaunchAgent")
    print("Startup plist ownership and read-only inventory passed")
    for kind in ToolKind.allCases where !kind.inventory { tools.model(kind).close() }
  }
}
