import AppKit
import Foundation

// Only unique items created by this test can be selected for the real Trash round trip.
@main
struct UninstallSmoke {
  static func check(_ value: Bool, _ message: String) throws {
    if !value { throw DiskError(message: message) }
  }

  @MainActor static func main() async throws {
    let fs = FileManager.default
    let home = fs.homeDirectoryForCurrentUser
    let uuid = UUID().uuidString
    let id = "org.tidybayfixture.test" + uuid
    let root = home.appendingPathComponent("TidyBay Test \(uuid)")
    let app = root.appendingPathComponent("蓝湾 \(uuid).prefPane")
    let plist = app.appendingPathComponent("Contents/Info.plist")
    let cache = home.appendingPathComponent("Library/Caches/\(id)")
    let keep = home.appendingPathComponent("Library/Caches/\(id).updater")
    try fs.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fs.removeItem(at: root) }
    try fs.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fs.createDirectory(at: cache, withIntermediateDirectories: false)
    defer { try? fs.removeItem(at: cache) }
    try fs.createDirectory(at: keep, withIntermediateDirectories: false)
    defer { try? fs.removeItem(at: keep) }
    let metadata = [
      "CFBundleName": "蓝湾 \(uuid)", "CFBundleIdentifier": id,
      "CFBundlePackageType": "BNDL", "CFBundleVersion": "1",
    ]
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: metadata, format: .binary, options: 0)
    try bytes.write(to: plist)
    let file = cache.appendingPathComponent("test.dat")
    try Data(repeating: 42, count: 5280).write(to: file)
    let job: UInt64 = try UninstallAPI.call("begin")
    defer { let _: Bool? = try? UninstallAPI.call("dismiss", job: job) }
    let preview: UninstallPreview = try await UninstallAPI.background(
      "inspect", job: job, ["paths": [app.path], "policy": [String: Any]()])
    let selected = preview.items.filter(\.suggested)
    try check(preview.apps.first?.identifier == id, "没有读取应用标识符")
    try check(Set(selected.map(\.path)) == [app.path, cache.path], "测试选择与预期不符，已取消")
    try check(preview.items.contains { $0.path == keep.path && !$0.suggested }, "没有标记疑似关联项")
    let moved: UninstallResult = try await UninstallAPI.background(
      "move", job: job, ["ids": selected.map(\.id), "policy": [String: Any]()])
    let allMoved =
      !fs.fileExists(atPath: app.path) && !fs.fileExists(atPath: cache.path)
      && fs.fileExists(atPath: keep.path)
    if moved.undoCount == 0 { throw DiskError(message: "无法撤销 \(moved.errors)") }
    // Give Finder time to attach its own Trash metadata before Undo.
    try await Task.sleep(for: .seconds(8))
    let restored: UninstallResult = try await UninstallAPI.background("restore")
    try check(allMoved && moved.errors.isEmpty && moved.undoCount == 2, "移到废纸篓失败 \(moved.errors)")
    try check(
      restored.errors.isEmpty && restored.completed.count == 2 && restored.undoCount == 0,
      "还原失败 \(restored.errors)")
    try check(try Data(contentsOf: plist) == bytes, "还原后应用信息不一致")
    try check(try Data(contentsOf: file) == Data(repeating: 42, count: 5280), "还原后缓存不一致")
    print("Uninstall preview, selection, real Trash and no-overwrite restore passed")
  }
}
