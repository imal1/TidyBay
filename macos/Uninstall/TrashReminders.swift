import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class TrashReminders: ObservableObject {
  private let service = SMAppService.loginItem(identifier: "local.mac.tidybay.trash-reminder")
  private var monitor: TrashMonitor?
  private let defaults: UserDefaults
  @Published private(set) var enabled: Bool
  @Published private(set) var background: SMAppService.Status = .notRegistered
  @Published private(set) var permissionNote: String?
  @Published private(set) var serviceNote: String?
  @Published var pending: [URL] = []
  private var deferred: [URL] = []
  weak var model: UninstallModel?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    enabled = defaults.bool(forKey: "uninstall.trashReminder")
  }

  func start(_ model: UninstallModel) {
    self.model = model
    refresh()
  }

  func refresh() {
    guard enabled else { return }
    if monitor == nil {
      monitor = TrashMonitor(
        changed: { [weak self] urls in self?.offer(urls) },
        status: { [weak self] message in
          if self?.enabled == true { self?.permissionNote = message }
        })
    }
    monitor?.update(TrashMonitor.locations())
  }

  func updateService() { background = service.status }

  func setEnabled(_ on: Bool) {
    if !on {
      updateService()
      if background == .enabled || background == .requiresApproval {
        setBackground(false)
        if background == .enabled || background == .requiresApproval { return }
      }
      monitor = nil
      pending = []
      deferred = []
      permissionNote = nil
    }
    enabled = on
    defaults.set(on, forKey: "uninstall.trashReminder")
    refresh()
  }

  func setBackground(_ on: Bool) {
    serviceNote = nil
    do {
      if on && enabled { try service.register() } else { try service.unregister() }
    } catch {
      serviceNote = "无法变更登录项 — \(error.localizedDescription)"
    }
    updateService()
  }

  func offer(_ incoming: [URL]) {
    guard enabled, let model else { return }
    deferred.append(contentsOf: incoming)
    if model.busy || model.confirming || model.showSettings {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
        if self?.deferred.isEmpty == false { self?.offer([]) }
      }
      return
    }
    let batch = deferred
    deferred = []
    for url in batch where !model.movedHere(url) && !pending.contains(url) {
      guard url.isFileURL, url.pathExtension.lowercased() == "app",
        FileManager.default.fileExists(atPath: url.path)
      else { continue }
      let id = Bundle(url: url)?.bundleIdentifier?.lowercased() ?? url.path
      if model.protectedApps[id] != nil || id.hasPrefix("local.mac.tidybay")
        || (model.protectApple && id.hasPrefix("com.apple."))
      {
        continue
      }
      pending.append(url)
    }
  }
}

struct UninstallSettings: View {
  @ObservedObject var model: UninstallModel
  @ObservedObject var reminders: TrashReminders
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section("应用保护") {
          Toggle("显示受保护的项目", isOn: $model.showProtected)
          Toggle("保护正在运行的应用", isOn: $model.protectRunning)
          Toggle("保护 Apple 应用", isOn: $model.protectApple)
          Text("macOS 系统位置和 TidyBay 自身始终受保护。").font(.caption).foregroundStyle(.secondary)
        }
        Section("额外保护") {
          if model.protectedApps.isEmpty {
            Text("右键点按应用，选择“加入保护列表”。").foregroundStyle(.secondary)
          }
          ForEach(model.protectedApps.keys.sorted(), id: \.self) { key in
            HStack {
              Text(model.protectedApps[key] ?? key).help(key)
              Spacer()
              Button("解除保护") { model.unprotect(key) }
            }
          }
        }
        Section("智能提醒") {
          Toggle(
            "从访达移除应用后，提醒我检查残留文件",
            isOn: Binding(get: { reminders.enabled }, set: { reminders.setEnabled($0) }))
          Text("只监测新移入废纸篓的应用，不会自动清理。").font(.caption).foregroundStyle(.secondary)
          if reminders.enabled {
            Toggle(
              "退出 TidyBay 后仍提醒（添加登录项）",
              isOn: Binding(
                get: {
                  reminders.background == .enabled || reminders.background == .requiresApproval
                },
                set: { reminders.setBackground($0) }))
            if reminders.background == .requiresApproval {
              Text("请在系统设置中允许 TidyBay 在后台运行。").foregroundStyle(.orange)
              Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let warning = reminders.permissionNote {
              Text(warning).foregroundStyle(.orange)
              Button("检查完全磁盘访问权限") { SystemAction.permissions() }
            }
            if let warning = reminders.serviceNote { Text(warning).foregroundStyle(.orange) }
          }
        }
      }.formStyle(.grouped)
      HStack {
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }.padding()
    }.frame(width: 480, height: 510)
      .onAppear { reminders.updateService() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        reminders.updateService()
        reminders.refresh()
      }
  }
}
