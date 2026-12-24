import AppKit
import Foundation

enum SoftwareKind: String, Decodable, CaseIterable {
  case app, plugin, widget
  var title: String {
    switch self {
    case .app: return "应用"
    case .plugin: return "插件"
    case .widget: return "小组件"
    }
  }

  static func accepts(_ url: URL) -> Bool {
    url.isFileURL
      && [
        "app", "wdgt", "widget", "plugin", "bundle", "prefpane", "qlgenerator", "saver",
        "mdimporter", "mailbundle", "component", "vst", "vst3", "osax", "driver", "colorpicker",
        "service", "action", "webplugin", "inputmanager", "qtplugin",
      ].contains(url.pathExtension.lowercased())
  }
}

struct InstalledSoftware: Decodable, Identifiable {
  let path, name, identifier, key, version: String
  let kind: SoftwareKind
  let user, trashed: Bool
  let locked: String?
  var id: String { path }
  var url: URL { URL(fileURLWithPath: path) }
  var subtitle: String {
    [version, user ? "当前用户" : "所有用户"].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

struct AppCatalog: Decodable {
  let apps: [InstalledSoftware]
  let warnings: [String]
}

struct UninstallItem: Decodable, Identifiable {
  let id, owner: Int
  let path, category, reason: String
  let bytes: UInt64
  let main, suggested: Bool
  let disabled: String?
  var url: URL { URL(fileURLWithPath: path) }
  var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

struct UninstallPreview: Decodable {
  let apps: [InstalledSoftware]
  let items: [UninstallItem]
  let warnings: [String]
}

struct UninstallResult: Decodable {
  let completed, errors, trashPaths: [String]
  let undoCount: Int
}

// The normal path is synchronous on the worker queue. Let Finder handle
// permission prompts for selected machine-wide items when macOS requires it.
private final class FinderMove: @unchecked Sendable {
  private let ready = DispatchSemaphore(value: 0)
  private var result: Result<URL, Error>?

  func recycle(_ url: URL) throws -> URL {
    guard !Thread.isMainThread else { throw DiskError(message: "请重新查找后重试") }
    DispatchQueue.main.async {
      NSWorkspace.shared.recycle([url]) { moved, error in
        if let target = moved[url] ?? moved.values.first {
          self.result = .success(target)
        } else {
          self.result = .failure(error ?? DiskError(message: "访达未能将项目移到废纸篓"))
        }
        self.ready.signal()
      }
    }
    ready.wait()
    return try result!.get()
  }
}

private let uninstallTrash: DiskTrashCallback = { path, buffer, capacity in
  guard let path, let buffer, capacity > 0 else { return false }
  let url = URL(fileURLWithPath: String(cString: path))
  do {
    var moved: NSURL?
    do {
      try FileManager.default.trashItem(at: url, resultingItemURL: &moved)
    } catch let error as CocoaError
      where error.code == .fileWriteNoPermission
      && (url.path.hasPrefix("/Applications/") || url.path.hasPrefix("/Library/"))
    {
      moved = try FinderMove().recycle(url) as NSURL
    }
    (moved?.path ?? "").withCString { _ = strlcpy(buffer, $0, capacity) }
    return true
  } catch {
    error.localizedDescription.withCString { _ = strlcpy(buffer, $0, capacity) }
    return false
  }
}

enum UninstallAPI {
  static func call<T: Decodable>(_ action: String, job: UInt64 = 0, _ fields: [String: Any] = [:])
    throws -> T
  {
    var request = fields
    request["action"] = action
    return try DiskAPI.call(
      "applications", job: job, ["request": request],
      trash: action == "move" ? uninstallTrash : nil)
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
