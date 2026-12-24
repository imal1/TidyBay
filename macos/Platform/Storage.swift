import AppKit
import Foundation

enum DiskAccess {
  static let includeProtected = "privacy.includeProtected"
  static var quiet: Bool { !UserDefaults.standard.bool(forKey: includeProtected) }
}

struct Volume: Identifiable {
  let url: URL
  let name: String
  let total, free, available: UInt64
  let isLocal, readOnly: Bool
  var id: String { url.path }
  var used: UInt64 { total - min(total, free) }
  var purgeable: UInt64 { available - min(available, free) }
  var fill: Double { total > 0 ? Double(total - min(total, available)) / Double(total) : 0 }
  var symbol: String { isLocal ? (id == "/" ? "internaldrive" : "externaldrive") : "network" }

  private static let keys: Set<URLResourceKey> = [
    .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsLocalKey,
    .volumeAvailableCapacityForImportantUsageKey, .volumeIsReadOnlyKey, .volumeIsBrowsableKey,
  ]

  static func mounted() -> [Volume] {
    let root = URL(fileURLWithPath: "/")
    var volumes = [Volume]()
    if let r = try? root.resourceValues(forKeys: keys) {
      let total = UInt64(max(r.volumeTotalCapacity ?? 0, 0))
      let free = UInt64(max(r.volumeAvailableCapacity ?? 0, 0))
      let available = max(free, UInt64(max(r.volumeAvailableCapacityForImportantUsage ?? 0, 0)))
      volumes.append(Volume(
        url: root, name: r.volumeName ?? "Macintosh HD", total: total,
        free: free, available: min(total, available), isLocal: true, readOnly: false))
    }
    // Get cached mount metadata without opening a removable/network volume
    // every time the overview refreshes. The caller owns this reentrant buffer.
    var mounts: UnsafeMutablePointer<statfs>?
    let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
    guard count > 0, let mounts else { return volumes }
    defer { Darwin.free(mounts) }
    for var mount in UnsafeBufferPointer(start: mounts, count: Int(count)) {
      guard mount.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { continue }
      let path = withUnsafeBytes(of: &mount.f_mntonname) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
      }
      guard path.hasPrefix("/Volumes/"), !path.hasPrefix("/Volumes/."),
        !volumes.contains(where: { $0.id == path }) else { continue }
      let url = URL(fileURLWithPath: path, isDirectory: true)
      let block = UInt64(mount.f_bsize)
      let total = mount.f_blocks.multipliedReportingOverflow(by: block)
      guard !total.overflow else { continue }
      let freeSpace = min(mount.f_bavail, mount.f_blocks) * block
      volumes.append(Volume(url: url, name: url.lastPathComponent, total: total.partialValue,
        free: freeSpace, available: freeSpace, isLocal: mount.f_flags & UInt32(MNT_LOCAL) != 0,
        readOnly: mount.f_flags & UInt32(MNT_RDONLY) != 0))
    }
    return volumes
  }
}

enum SystemAction {
  static func chooseFolders() -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = "开始扫描"
    return panel.runModal() == .OK ? panel.urls : []
  }

  static func reveal(_ item: DiskItem) {
    NSWorkspace.shared.activateFileViewerSelecting([item.url])
  }

  static func permissions(fullDisk: Bool = true) {
    let pane = fullDisk ? "Privacy_AllFiles" : "Privacy_FilesAndFolders"
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
      NSWorkspace.shared.open(url)
    }
  }

  static func diskUtility() {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskUtility") {
      NSWorkspace.shared.open(url)
    }
  }
}
