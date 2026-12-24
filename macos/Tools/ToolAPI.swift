import AppKit
import Foundation

enum ToolKind: String, CaseIterable, Identifiable {
  case developer, ai, duplicates, messenger, leftovers, startup, downloads, browser, permissions
  static let optionalTools: [ToolKind] = [.developer, .ai, .messenger, .downloads]
  var id: String { rawValue }
  var title: String {
    switch self {
    case .developer: return "开发者清理"
    case .ai: return "AI 工具清理"
    case .duplicates: return "重复文件清理"
    case .messenger: return "微信与 QQ 清理"
    case .leftovers: return "应用历史残留"
    case .startup: return "启动项管理"
    case .downloads: return "下载目录整理"
    case .browser: return "浏览器隐私清理"
    case .permissions: return "应用权限管理"
    }
  }
  var symbol: String {
    switch self {
    case .developer: return "hammer"
    case .ai: return "sparkles"
    case .duplicates: return "doc.on.doc"
    case .messenger: return "bubble.left.and.bubble.right"
    case .leftovers: return "square.dashed"
    case .startup: return "power"
    case .downloads: return "arrow.down.circle"
    case .browser: return "globe"
    case .permissions: return "hand.raised"
    }
  }
  var summary: String {
    switch self {
    case .developer: return "检查包管理器、Xcode 和编辑器的缓存。添加工作区后也会查找各项目的构建产物与依赖。"
    case .ai:
      return "检查 Codex、Claude、Cursor 等的日志和缓存，以及 Ollama 和 LM Studio 的本地模型。保留会话、配置和 Skills 目录。"
    case .duplicates: return "选取一个或多个文件夹，按内容逐字节核对。优先保留第一处位置中的文件，可在结果中改选。"
    case .messenger: return "按账号整理本机微信与 QQ 的图片、视频和附件。可以导出副本，或校验副本后再将原件移到废纸篓。"
    case .leftovers: return "比对已安装应用和资源库中的标识符。外接盘上的应用、插件或其他版本可能仍在使用这些文件。"
    case .downloads: return "按类型和时间筛选“下载”中的文件。可将它们移入同类文件夹，或移到废纸篓。跳过子文件夹和未完成的下载。"
    case .browser: return "按浏览器和配置查看缓存、独立历史文件及网站存储。Cookie 和与书签共用数据库的历史记录由浏览器管理。"
    case .startup: return "查看登录时打开的项目和后台服务。系统登记状态不代表进程正在运行。"
    case .permissions: return "查看应用声明的权限用途。实际授权状态和开关在系统的“隐私与安全性”中。"
    }
  }
  var inventory: Bool { self == .permissions || self == .startup }
  var acceptsFolders: Bool { self == .duplicates || self == .developer || self == .messenger }
  var note: String {
    switch self {
    case .developer: return "清理前请暂停构建并退出 IDE。构建结果和依赖可能需要重新编译或下载。"
    case .ai: return "请退出相关工具和命令行服务。模型需要重新下载才能使用。"
    case .duplicates: return "移走前将再核对保留的文件。请核对路径，内容相同的文件也可能有不同的用途。"
    case .messenger: return "附件可能无法从聊天中重新下载。请先退出微信和 QQ，建议先导出副本。"
    case .leftovers: return "这些是疑似残留，可能仍被其他软件使用。请核对外接盘、备份和未登记的应用。"
    case .browser: return "请完全退出浏览器。移走网站数据可能导致离线内容丢失，需要重新登录。"
    case .downloads: return "请确认所选文件已无需使用，或另有备份。"
    default: return ""
    }
  }
}

struct ToolRow: Identifiable, Decodable {
  let id, count, copies: Int
  let path, title, category, source, reason: String
  let bytes: UInt64
  let modified: Int64
  let directory, manual, checked, suggested, context: Bool
  let group: Int?
  let disabled: String?
  var url: URL { URL(fileURLWithPath: path) }
  var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

struct ToolPage: Decodable {
  let rows: [ToolRow]
  let total, groups, matches, offset, selected, selectedManual, outside, skipped: Int
  let bytes, selectedBytes, revision: UInt64
  let issues, categories, sources: [String]
  let canSelect, exportOnly: Bool
}

struct ToolQuery: Equatable {
  var text = ""
  var category = ""
  var source = ""
  var days = 0
  var sort = "size"
  func fields(_ offset: Int, reviewing: Bool = false) -> [String: Any] {
    [
      "text": text, "category": category, "source": source, "days": days, "sort": sort,
      "offset": offset, "selectedOnly": reviewing,
    ]
  }
}

struct ToolProgress: Decodable {
  let stage, current: String
  let count: Int
  let bytes: UInt64
}

struct ToolOutcome: Decodable {
  let completed, failed: Int
  let stopped: Bool
  let bytes: UInt64
  let issues: [String]
}

enum ToolAction: String, Identifiable {
  case trash, sort, export, transfer
  var id: String { rawValue }
  var title: String {
    switch self {
    case .trash: return "移到废纸篓"
    case .sort: return "分类整理"
    case .export: return "导出副本"
    case .transfer: return "迁移附件"
    }
  }
  var requiresTarget: Bool { self == .export || self == .transfer }
}

private struct ToolTarget: Decodable {
  let path: String
  let app: String?
  let orphan: Bool
}

private let recycleToolItem: DiskTrashCallback = { input, errorBuffer, capacity in
  guard let input, let errorBuffer, capacity > 0 else { return false }
  return autoreleasepool {
    do {
      let target = try JSONDecoder().decode(
        ToolTarget.self, from: Data(bytes: input, count: strlen(input)))
      let url = URL(fileURLWithPath: target.path)
      if let app = target.app {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: app).isEmpty {
          throw DiskError(message: "应用正在运行，请退出后重试")
        }
        if target.orphan,
          let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app),
          FileManager.default.fileExists(atPath: installed.path)
        {
          throw DiskError(message: "发现关联应用，已保留此项目")
        }
      }
      let values = try url.resourceValues(forKeys: [
        .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey,
      ])
      guard values.isSymbolicLink != true, values.isAliasFile != true,
        values.isRegularFile == true || (values.isDirectory == true && values.isPackage != true)
      else { throw DiskError(message: "已跳过链接、替身或软件包") }
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      return true
    } catch {
      error.localizedDescription.withCString { _ = strlcpy(errorBuffer, $0, capacity) }
      return false
    }
  }
}

enum ToolAPI {
  static func call<T: Decodable>(_ action: String, job: UInt64 = 0, _ fields: [String: Any] = [:])
    throws -> T
  {
    var request = fields
    request["action"] = action
    return try DiskAPI.call(
      "tools", job: job, ["request": request], trash: action == "perform" ? recycleToolItem : nil)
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
