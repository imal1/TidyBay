import Foundation
import SwiftUI

// Runs directly against the same static library as the application, without
// driving the user's keyboard or needing an unlocked display.
@main
struct NativeSmoke {
  @MainActor static func waitFor(_ description: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while !condition() {
      if ContinuousClock.now > deadline { throw DiskError(message: "等待超时 — " + description) }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @MainActor static func main() async throws {
    if CommandLine.arguments.contains("--tools") { try await tools(); return }
    if CommandLine.arguments.contains("--maintenance") { try await maintenance(); return }
    let manager = FileManager.default
    let root = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent("target/native-\(UUID())")
    try manager.createDirectory(at: root.appendingPathComponent("Folder/Inner"), withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let file = root.appendingPathComponent("Folder/Inner/文件.txt")
    try Data(repeating: 65, count: 10000).write(to: file)
    try Data(repeating: 66, count: 50).write(to: root.appendingPathComponent("Small"))
    let run = ScanModel(root: root, volume: nil)
    defer { run.close() }
    try await waitFor("首次扫描") { run.page != nil || run.failure != nil || run.error != nil }
    guard let page = run.page, let folder = page.rows.first else {
      throw DiskError(message: run.failure ?? run.error ?? "扫描结果为空")
    }
    precondition(page.rows.count == 2 && page.totals.files == 2 && page.totals.logical == 10050)
    precondition(folder.name == "Folder" && page.arcs.count >= 3)
    let layout = RingLayout(side: 400)
    precondition(layout.hit(CGPoint(x: 210, y: 110), arcs: page.arcs) == 0)
    precondition(layout.hit(CGPoint(x: 200, y: 200), arcs: page.arcs) == nil)
    precondition(layout.hit(CGPoint(x: 0, y: 0), arcs: page.arcs) == nil)
    run.navigate(Location(folder: folder.id))
    try await waitFor("进入目录") { run.page?.folder.id == folder.id }
    run.history(previous: true)
    try await waitFor("返回") { run.page?.folder.id == 0 }
    run.search("文件")
    try await waitFor("搜索文件") { run.page?.rows.first?.name == "文件.txt" }
    guard let item = run.page?.rows.first else { fatalError("搜索结果为空") }
    precondition(item.path == file.path)
    run.toggle(item)
    precondition(run.collection.items.count == 1, run.error ?? "未加入待清理")
    run.beginCleanup(permanent: false, confirmation: "")
    precondition(run.remaining == 5)
    run.cancelCleanup()
    precondition(run.remaining == nil && manager.fileExists(atPath: file.path))
    run.clear()
    precondition(run.collection.items.isEmpty)
    try Data(repeating: 67, count: 1).write(to: file, options: .atomic)
    precondition(!run.verified(item) && run.stale.contains(item.id))
    run.error = nil
    run.navigate(Location(largest: true))
    try await waitFor("大文件") { run.page?.rows.count == 2 && run.page?.rows.first?.name == "文件.txt" }
    precondition(!run.busy, "撤销后不能重新进入倒计时")
    run.step(1)
    precondition(run.selected?.id == run.page?.rows.first?.id)
    run.rescan()
    try await waitFor("重新扫描") { run.page?.totals.logical == 51 }
    precondition(run.stale.isEmpty)
    precondition(run.error == nil && run.failure == nil)
    run.close()
    let volumes = Volume.mounted()
    precondition(volumes.first?.id == "/" && (volumes.first?.total ?? 0) > 0)
    try await testUninstall(root)
    print("Native bridge, navigation, ring hit testing, search, collector cancellation, rescan and volumes passed")
  }
}
