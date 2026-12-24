import AppKit
import Foundation

private struct CacheTarget: Decodable {
  let path: String
  let identifier: String?
}

// Only a regular file revalidated by the Rust cache index reaches this callback.
private let recycleCacheFile: DiskTrashCallback = { input, errorBuffer, capacity in
  guard let input, let errorBuffer, capacity > 0 else { return false }
  return autoreleasepool {
    do {
      let data = Data(bytes: input, count: strlen(input))
      let target = try JSONDecoder().decode(CacheTarget.self, from: data)
      if let id = target.identifier,
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
      {
        throw DiskError(message: "应用已启动，请退出后重新扫描。")
      }
      let url = URL(fileURLWithPath: target.path)
      let values = try url.resourceValues(forKeys: [
        .isRegularFileKey, .isAliasFileKey, .isSymbolicLinkKey, .isPackageKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink == false,
        values.isAliasFile != true,
        values.isPackage != true
      else { throw DiskError(message: "跳过替身、链接或软件包。") }
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      return true
    } catch {
      error.localizedDescription.withCString { _ = strlcpy(errorBuffer, $0, capacity) }
      return false
    }
  }
}

enum MaintenanceAPI {
  static func call<T: Decodable>(_ action: String, job: UInt64 = 0, _ fields: [String: Any] = [:])
    throws -> T
  {
    var request = fields
    request["action"] = action
    return try DiskAPI.call(
      "maintenance", job: job, ["request": request],
      trash: action == "clean" ? recycleCacheFile : nil)
  }

  static func background<T: Decodable>(
    _ action: String, job: UInt64 = 0, _ fields: [String: Any] = [:]
  ) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try call(action, job: job, fields) })
      }
    }
  }
}

struct CacheOptions {
  var user = true
  var system = true
  var browsers = true
  var containers = false
  var recognizedOnly = false
  var days = 0
  var valid: Bool { user || system || browsers || containers }
  var fields: [String: Any] {
    [
      "user": user, "system": system, "browsers": browsers,
      "containers": containers, "recognizedOnly": recognizedOnly, "days": days,
    ]
  }
  var description: String {
    var kinds: [String] = []
    if user { kinds.append("用户") }
    if browsers { kinds.append("浏览器") }
    if system { kinds.append("系统") }
    if containers { kinds.append("沙盒") }
    var text = kinds.joined(separator: "、") + "缓存"
    text += days == 0 ? " · 不限时间" : " · \(days) 天前"
    if recognizedOnly { text += " · 仅已识别应用" }
    return text
  }
}

struct CacheOwner: Decodable {
  let name, identifier, path: String
}
struct CacheGroup: Decodable, Identifiable {
  let id: Int
  let title, scope, path: String
  let app: CacheOwner?
  let count: Int
  let modified: Int64
  let bytes: UInt64
  var url: URL { URL(fileURLWithPath: path) }
  var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
}
struct CacheFile: Decodable, Identifiable {
  let id: Int
  let path: String
  let bytes: UInt64
  let modified: Int64
  var url: URL { URL(fileURLWithPath: path) }
}
struct CacheReport: Decodable {
  let groups: [CacheGroup]
  let count, ignored, restricted: Int
  let bytes: UInt64
  let issues: [String]
  let stopped: Bool
}
struct CacheProgress: Decodable {
  let current: String
  let processed: Int
  let bytes: UInt64
}
struct CacheOutcome: Decodable {
  let moved, skipped, failed: Int
  let bytes: UInt64
  let stopped: Bool
  let issues: [String]
}

enum CacheFlush: String, Identifiable {
  case dns, disk
  var id: String { rawValue }
  var title: String { self == .dns ? "刷新 DNS 缓存" : "刷新磁盘读缓存" }
  var explanation: String {
    self == .dns
      ? "系统将重新解析域名。此操作不会修改 DNS 服务器或浏览记录，需要管理员授权。"
      : "刷新内存中的文件系统缓存，磁盘读取可能暂时变慢。此操作不会删除磁盘文件，需要管理员授权。"
  }

  // Only fixed system operations. No editable strings, file paths or passwords
  // are interpolated into the authorized command.
  var script: String {
    switch self {
    case .dns:
      return
        #"do shell script "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder" with administrator privileges"#
    case .disk: return #"do shell script "/usr/sbin/purge" with administrator privileges"#
    }
  }

  func run() throws {
    let task = Process()
    let output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-e", script]
    task.standardError = output
    task.standardOutput = FileHandle.nullDevice
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    if task.terminationStatus != 0 {
      let text = String(decoding: data, as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
      throw DiskError(
        message: text.contains("(-128)") ? "已取消授权" : (text.isEmpty ? "系统未完成操作" : text))
    }
  }
}
