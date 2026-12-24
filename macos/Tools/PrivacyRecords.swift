import Foundation
import SQLite3

// A best-effort, user-initiated view of existing privacy decisions. Permission
// declarations alone never imply a grant. Settings remains authoritative.
enum PrivacyRecords {
  private static let services: [String: (String, String)] = [
    "kTCCServiceCamera": ("摄像头", "Privacy_Camera"),
    "kTCCServiceMicrophone": ("麦克风", "Privacy_Microphone"),
    "kTCCServiceAddressBook": ("通讯录", "Privacy_Contacts"),
    "kTCCServiceCalendar": ("日历", "Privacy_Calendars"),
    "kTCCServiceReminders": ("提醒事项", "Privacy_Reminders"),
    "kTCCServicePhotos": ("照片", "Privacy_Photos"),
    "kTCCServiceBluetoothAlways": ("蓝牙", "Privacy_Bluetooth"),
    "kTCCServiceSystemPolicyAllFiles": ("完全磁盘访问权限", "Privacy_AllFiles"),
    "kTCCServiceAccessibility": ("辅助功能", "Privacy_Accessibility"),
    "kTCCServiceScreenCapture": ("屏幕录制", "Privacy_ScreenCapture"),
    "kTCCServiceListenEvent": ("输入监控", "Privacy_ListenEvent"),
    "kTCCServiceSpeechRecognition": ("语音识别", "Privacy_SpeechRecognition"),
    "kTCCServiceSystemPolicyDesktopFolder": ("桌面", "Privacy_FilesAndFolders"),
    "kTCCServiceSystemPolicyDocumentsFolder": ("文稿", "Privacy_FilesAndFolders"),
    "kTCCServiceSystemPolicyDownloadsFolder": ("下载", "Privacy_FilesAndFolders"),
    "kTCCServiceSystemPolicyNetworkVolumes": ("网络卷", "Privacy_FilesAndFolders"),
    "kTCCServiceSystemPolicyRemovableVolumes": ("外接卷", "Privacy_FilesAndFolders"),
  ]

  struct App {
    let name, path, identifier: String
  }

  private static func decisions(at file: URL, known: Set<String>) -> [String: [String: Set<Int32>]]?
  {
    guard file.isFileURL,
      file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    else { return nil }
    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
    let status = sqlite3_open_v2(file.path, &db, flags, nil)
    defer { if let db { sqlite3_close(db) } }
    guard status == SQLITE_OK, let db, sqlite3_db_readonly(db, "main") == 1 else { return nil }
    sqlite3_busy_timeout(db, 200)
    var query: OpaquePointer?
    let sql =
      "SELECT client, service, auth_value FROM access WHERE client_type=0 AND auth_value IN (0,2,3)"
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { return nil }
    defer { sqlite3_finalize(query) }
    var results: [String: [String: Set<Int32>]] = [:]
    while true {
      let next = sqlite3_step(query)
      if next == SQLITE_DONE { return results }
      guard next == SQLITE_ROW else { return nil }
      guard let rawClient = sqlite3_column_text(query, 0),
        let rawService = sqlite3_column_text(query, 1)
      else { continue }
      let identifier = String(cString: rawClient).lowercased()
      let service = String(cString: rawService)
      guard known.contains(identifier), services[service] != nil else { continue }
      results[identifier, default: [:]][service, default: []].insert(sqlite3_column_int(query, 2))
    }
  }

  static func augment(_ report: SystemInventory, apps: [App], files: [URL]) -> SystemInventory {
    var output = report
    let installed = Dictionary(grouping: apps.filter { !$0.identifier.isEmpty }) {
      $0.identifier.lowercased()
    }
    var records = [String: [String: Set<Int32>]]()
    for url in files {
      guard let values = decisions(at: url, known: Set(installed.keys)) else {
        let location = url.path.hasPrefix("/Library/") ? "系统" : "当前用户"
        output.warnings.append("\(location)授权记录不可用。系统可能限制访问，或当前版本的记录格式不兼容。可直接前往“隐私与安全性”查看。")
        continue
      }
      for (id, entries) in values {
        for (key, states) in entries {
          records[id, default: [:]][key, default: []].formUnion(states)
        }
      }
    }
    for (id, entries) in records {
      guard let copies = installed[id], copies.count == 1, let app = copies.first else { continue }
      for (key, states) in entries {
        guard let (category, panel) = services[key] else { continue }
        let state: String
        switch states {
        case [2]: state = "记录允许"
        case [0]: state = "记录拒绝"
        case [3]: state = "有限访问"
        default: state = "记录不一致"
        }
        if let i = output.entries.firstIndex(where: {
          $0.identifier.lowercased() == id && $0.category == category
        }) {
          output.entries[i].decision = state
        } else {
          output.entries.append(
            SystemEntry(
              name: app.name, category: category, identifier: app.identifier,
              detail: "本机授权记录，实际状态请在系统设置中核对。", owner: "授权记录", key: panel, path: app.path,
              enabled: nil, decision: state))
        }
      }
    }
    output.entries.sort { a, b in
      if (a.decision != nil) != (b.decision != nil) { return a.decision != nil }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    return output
  }

  static func requested(_ report: SystemInventory) async throws -> SystemInventory {
    let catalog: AppCatalog = try await UninstallAPI.background("list")
    let apps = catalog.apps.filter { $0.kind == .app }.map {
      App(name: $0.name, path: $0.path, identifier: $0.identifier)
    }
    return await Task.detached(priority: .userInitiated) {
      let home = FileManager.default.homeDirectoryForCurrentUser
      let path = "Library/Application Support/com.apple.TCC/TCC.db"
      return augment(
        report, apps: apps,
        files: [home.appendingPathComponent(path), URL(fileURLWithPath: "/" + path)])
    }.value
  }
}
