import AppKit
import Darwin
import Foundation

// A baseline is recorded before listening. Existing items and renames within
// the Trash must not prompt. Only metadata for top-level .app bundles is read.
final class TrashMonitor {
  private struct Identity: Hashable {
    let volume: dev_t
    let inode: ino_t
  }

  private final class Watch {
    var baseline: Set<Identity>
    let source: DispatchSourceFileSystemObject
    var pending: DispatchWorkItem?
    init(_ keys: Set<Identity>, source: DispatchSourceFileSystemObject) {
      baseline = keys
      self.source = source
    }
    deinit {
      pending?.cancel()
      source.cancel()
    }
  }

  private let queue = DispatchQueue(label: "local.mac.tidybay.trash", qos: .utility)
  private var watches: [URL: Watch] = [:]
  private var denied: Set<URL> = []
  private let changed: ([URL]) -> Void
  private let status: (String?) -> Void

  init(changed: @escaping ([URL]) -> Void, status: @escaping (String?) -> Void) {
    self.changed = changed
    self.status = status
  }

  static func locations() -> [URL] {
    let manager = FileManager.default
    let volumes =
      manager.mountedVolumeURLs(
        includingResourceValuesForKeys: [.volumeIsLocalKey],
        options: .skipHiddenVolumes) ?? []
    let home = manager.homeDirectoryForCurrentUser.appendingPathComponent(
      ".Trash", isDirectory: true)
    return [home]
      + volumes.compactMap { url in
        guard url.deletingLastPathComponent().path == "/Volumes",
          (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        else { return nil }
        return url.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
      }
  }

  func update(_ locations: [URL]) {
    queue.async {
      self.watches = self.watches.filter { locations.contains($0.key) }
      self.denied.formIntersection(locations)
      var issue: String?
      for root in locations where self.watches[root] == nil {
        if !self.denied.contains(root) {
          do { try self.watch(root) } catch {
            if (error as? CocoaError)?.code == .fileReadNoPermission { self.denied.insert(root) }
          }
        }
        if root == locations.first && self.watches[root] == nil {
          issue = "无法读取废纸篓。请检查完全磁盘访问权限，授权后重新启动。"
        }
      }
      let message = issue
      DispatchQueue.main.async { self.status(message) }
    }
  }

  private func entries(_ root: URL) throws -> [Identity: URL] {
    let files = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil,
      options: .skipsHiddenFiles)
    var found: [Identity: URL] = [:]
    for url in files where url.pathExtension.lowercased() == "app" {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
      found[Identity(volume: info.st_dev, inode: info.st_ino)] = url
    }
    return found
  }

  private func watch(_ root: URL) throws {
    let fd = open(root.path, O_EVTONLY | O_NOFOLLOW | O_DIRECTORY)
    guard fd >= 0 else {
      let code = errno
      if code == EACCES || code == EPERM { throw CocoaError(.fileReadNoPermission) }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .rename, .delete, .revoke], queue: queue)
    source.setCancelHandler { close(fd) }
    let initial: [Identity: URL]
    do { initial = try entries(root) } catch {
      source.cancel()
      source.resume()
      throw error
    }
    let watch = Watch(Set(initial.keys), source: source)
    watches[root] = watch
    source.setEventHandler { [weak self, weak watch] in
      guard let self, let watch else { return }
      if !watch.source.data.intersection([.rename, .delete, .revoke]).isEmpty {
        self.watches.removeValue(forKey: root)
        return
      }
      watch.pending?.cancel()
      let pending = DispatchWorkItem { [weak self, weak watch] in
        guard let self, let watch else { return }
        do {
          let snapshot = try self.entries(root)
          let new = snapshot.filter { !watch.baseline.contains($0.key) }.map(\.value)
          watch.baseline = Set(snapshot.keys)
          if !new.isEmpty { DispatchQueue.main.async { self.changed(new) } }
        } catch {
          self.watches.removeValue(forKey: root)
          if (error as? CocoaError)?.code == .fileReadNoPermission { self.denied.insert(root) }
          DispatchQueue.main.async { self.status("无法继续读取废纸篓，请检查权限。") }
        }
      }
      watch.pending = pending
      self.queue.asyncAfter(deadline: .now() + .milliseconds(450), execute: pending)
    }
    source.resume()
  }
}
