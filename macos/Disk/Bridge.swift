import Foundation

struct DiskError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

private struct Reply<T: Decodable>: Decodable {
  let data: T?
  let error: String?
}

// Paths accepted here come from the native scan index after Rust preflight.
private let moveToTrash: DiskTrashCallback = { path, buffer, capacity in
  guard let path, let buffer, capacity > 0 else { return false }
  do {
    try FileManager.default.trashItem(
      at: URL(fileURLWithPath: String(cString: path)),
      resultingItemURL: nil)
    return true
  } catch {
    error.localizedDescription.withCString { message in
      _ = strlcpy(buffer, message, capacity)
    }
    return false
  }
}

enum DiskAPI {
  static func nextStatus(job: UInt64) async throws -> ScanStatus {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try call("poll", job: job, ["wait": true]) })
      }
    }
  }

  static func call<T: Decodable>(_ op: String, job: UInt64 = 0, _ fields: [String: Any] = [:],
    trash: DiskTrashCallback? = nil
  ) throws -> T {
    var body = fields
    body["op"] = op
    body["job"] = job
    let request = try JSONSerialization.data(withJSONObject: body)
    let response = String(decoding: request, as: UTF8.self).withCString {
      disk_call($0, op == "execute" ? moveToTrash : trash)
    }
    guard let response else { throw DiskError(message: "磁盘服务无响应") }
    defer { disk_release(response) }
    let bytes = Data(bytes: response, count: strlen(response))
    let reply = try JSONDecoder().decode(Reply<T>.self, from: bytes)
    guard let data = reply.data else {
      throw DiskError(message: reply.error ?? "磁盘操作未完成")
    }
    return data
  }
}

struct Totals: Decodable {
  var files, folders, allocated, logical, inaccessible, otherMounts, duplicateLinks, duplicateClones: UInt64
}

struct ProgressState: Decodable {
  let totals: Totals
  let current: String
}

struct ScanStatus: Decodable {
  let done: Bool
  let failure: String?
  let progress: ProgressState
}

struct ScanIssue: Decodable, Identifiable {
  let id: Int
  let path, message: String
}

enum Metric: String, CaseIterable {
  case allocated, logical
  var label: String { self == .allocated ? "磁盘占用" : "逻辑大小" }
}

struct DiskItem: Decodable, Identifiable {
  let id, parent, rank, descendants: Int
  let name, path, kind, state: String
  let allocated, logical: UInt64
  let modified: Int64
  let incomplete, package: Bool

  var url: URL { URL(fileURLWithPath: path) }
  var isDirectory: Bool { kind == "directory" }
  var canEnter: Bool { isDirectory && !["restricted", "unreadable", "otherMount", "revisited"].contains(state) }
  var isLink: Bool { kind == "symlink" }
  var symbol: String {
    if package { return "shippingbox" }
    if isLink { return "arrow.turn.up.right" }
    if incomplete { return "exclamationmark.triangle" }
    return isDirectory ? "folder" : "doc"
  }
  var note: String? {
    switch state {
    case "hardLink": return "硬链接"
    case "duplicateLink": return "硬链接 · 已计入"
    case "clone": return "APFS 克隆"
    case "duplicateClone": return "克隆 · 已计入"
    case "restricted": return "访问受限"
    case "unreadable": return "无法读取"
    case "otherMount": return "其他卷"
    case "revisited": return "已扫描"
    default: return incomplete ? "部分未读取" : (isLink ? "符号链接" : nil)
    }
  }
  func bytes(_ metric: Metric) -> UInt64 { metric == .allocated ? allocated : logical }
}

struct ArcSlice: Decodable {
  let start, end: Double
  let level, color, folder, offset, count: Int
  let item: DiskItem?
  let bytes: UInt64
  var name: String { item?.name ?? (count > 0 ? "其余 \(count) 项" : "未归入文件的空间") }
}

struct DiskPage: Decodable {
  let folder: DiskItem
  let trail, rows: [DiskItem]
  let count, offset: Int
  let arcs: [ArcSlice]
  let hidden: UInt64
  let totals: Totals
  let issues: [ScanIssue]
}

struct CollectionState: Decodable {
  var items: [DiskItem] = []
  var allocated: UInt64 = 0
}

struct Outcome: Decodable {
  let completed, errors: [String]
}

func sizeText(_ bytes: UInt64) -> String {
  if bytes == 0 { return "0 B" }
  return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}
