import AppKit
import ServiceManagement
import SwiftUI

struct SystemEntry: Decodable {
  let name, category, identifier, detail, owner, key: String
  let path: String?
  let enabled: Bool?
  var decision: String?
}

struct SystemInventory: Decodable {
  var entries: [SystemEntry]
  var warnings: [String]
}

@MainActor final class InventoryModel: ObservableObject {
  let kind: ToolKind
  @Published private(set) var report: SystemInventory?
  @Published private(set) var loading = false
  @Published var query = ""
  @Published var category = ""
  @Published var error: String?
  @Published var onlyEnabled = false
  @Published var onlyRecords = false
  @Published private(set) var showRecords = false
  init(_ kind: ToolKind) { self.kind = kind }

  var categories: [String] { Array(Set(report?.entries.map(\.category) ?? [])).sorted() }
  var visible: [SystemEntry] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return report?.entries.filter { item in
      (category.isEmpty || category == item.category)
        && (!onlyEnabled || item.enabled == true)
        && (!onlyRecords || item.decision != nil)
        && (text.isEmpty
          || [item.name, item.identifier, item.detail, item.owner, item.category, item.path ?? ""]
            .contains { $0.localizedStandardContains(text) })
    } ?? []
  }
  func requestRecords(_ enabled: Bool) {
    guard !loading, kind == .permissions else { return }
    showRecords = enabled
    onlyRecords = false
    report = nil
    refresh()
  }
  func refresh() {
    guard !loading else { return }
    loading = true
    error = nil
    Task {
      defer { loading = false }
      do {
        let base: SystemInventory = try await ToolAPI.background(kind.rawValue)
        report = showRecords ? try await PrivacyRecords.requested(base) : base
        if !categories.contains(category) { category = "" }
      } catch { self.error = error.localizedDescription }
    }
  }
}

struct InventoryView: View {
  @ObservedObject var model: InventoryModel
  @State private var issues: [String] = []
  @State private var showingIssues = false
  @State private var openedSettings = false
  @State private var loginRequest = false
  @State private var recordRequest = false
  @State private var selfLogin: SMAppService.Status = .notRegistered
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  private var startup: Bool { model.kind == .startup }
  private var palette: GlassPalette {
    GlassPalette(scheme: scheme, material: material, reduceTransparency: reduceTransparency)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(startup ? "登录项与后台服务" : "按应用查看权限").font(.title2.bold())
          Spacer()
          if let report = model.report, !report.warnings.isEmpty {
            Button("查看提示") {
              issues = report.warnings
              showingIssues = true
            }
          }
          if startup {
            Button("管理系统登录项…") { openSettings("") }.buttonStyle(.borderedProminent)
          } else {
            Button(model.showRecords ? "关闭授权记录" : "读取授权记录…") {
              if model.showRecords { model.requestRecords(false) } else { recordRequest = true }
            }.disabled(model.loading)
            privacyMenu
          }
        }
        Text(model.kind.summary).foregroundStyle(.secondary).font(.callout)
        if startup {
          HStack {
            Label("登录时打开 TidyBay", systemImage: "power")
            Spacer()
            if selfLogin == .requiresApproval {
              Button("前往系统设置批准…") { openSettings("") }.buttonStyle(.link)
            } else if selfLogin == .notFound {
              Text("系统未找到此登录项").font(.caption).foregroundStyle(.secondary)
            }
            Toggle(
              "登录时打开 TidyBay",
              isOn: Binding(
                get: { selfLogin == .enabled || selfLogin == .requiresApproval },
                set: { _ in loginRequest = true })
            )
            .labelsHidden().toggleStyle(.switch).accessibilityLabel("登录时打开 TidyBay")
            .disabled(selfLogin == .notFound)
          }.padding(.horizontal, 14).padding(.vertical, 10).glassCard(radius: 12)
        }
        HStack(spacing: 10) {
          GlassSearchField(placeholder: "搜索名称、标识符或路径", text: $model.query)
          Picker("类别", selection: $model.category) {
            Text("全部类别").tag("")
            ForEach(model.categories, id: \.self) { Text($0).tag($0) }
          }.labelsHidden().frame(width: 148)
          if startup {
            Toggle("只看已启用", isOn: $model.onlyEnabled).toggleStyle(.checkbox).fixedSize()
          } else if model.showRecords {
            Toggle("只看有记录", isOn: $model.onlyRecords).toggleStyle(.checkbox).fixedSize()
          }
        }
      }.padding(.horizontal, 20).padding(.vertical, 16)
      Rectangle().fill(palette.line).frame(height: 1)
      let rows = model.visible
      List(rows.indices, id: \.self) { i in
        let item = rows[i]
        HStack(spacing: 12) {
          if !startup, let path = item.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().aspectRatio(
              contentMode: .fit
            ).frame(width: 32, height: 32)
          } else {
            Image(systemName: startup ? "gearshape.2" : "app").foregroundStyle(.secondary).font(
              .title2
            ).frame(width: 30)
          }
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
              Text(item.category).font(.caption).foregroundStyle(.secondary).fixedSize()
              if item.enabled != nil {
                Text(item.enabled == true ? "已启用" : "已停用").font(.caption).foregroundStyle(
                  item.enabled == true ? Color.green : Color.secondary
                ).fixedSize()
              } else if startup {
                Text("状态未知").font(.caption).foregroundStyle(.secondary).fixedSize()
              } else if let state = item.decision {
                Text(state).font(.caption).foregroundStyle(
                  state == "记录允许" ? Color.green : Color.secondary
                ).fixedSize()
              }
            }
            if startup {
              Text([item.owner, item.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(
                .caption
              ).foregroundStyle(.secondary).lineLimit(1)
            } else {
              Text(item.detail.isEmpty ? "应用声明了此用途" : item.detail).lineLimit(2).font(.callout)
                .foregroundStyle(.secondary).help(item.detail)
            }
            Text(startup ? (item.path ?? item.identifier) : item.identifier)
              .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
          Spacer(minLength: 0)
          if let path = item.path {
            Button {
              NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
              Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless).help("在访达中显示")
          }
          Button(startup ? "管理…" : "查看授权…") { openSettings(item.key) }.buttonStyle(.bordered)
            .fixedSize()
        }.padding(.vertical, 6).help(item.path ?? item.identifier).listRowBackground(Color.clear)
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      .overlay {
        if model.loading && model.report == nil {
          ProgressView("正在读取\(model.kind.title)…")
        } else if rows.isEmpty {
          Text("没有符合条件的项目").foregroundStyle(.secondary)
        }
      }
      Rectangle().fill(palette.line).frame(height: 1)
      HStack {
        Text("\(rows.count) / \(model.report?.entries.count ?? 0) 项").monospacedDigit()
        if model.loading { ProgressView().controlSize(.small) }
        Spacer()
        Text(startup ? "第三方项目由系统设置管理。" : (model.showRecords ? "未显示记录的项目请到系统设置核对。" : "用途声明不代表已经授权。"))
      }.font(.callout).foregroundStyle(.secondary).padding(14)
    }
      .onAppear {
        updateLogin()
        if model.report == nil { model.refresh() }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        if openedSettings {
          openedSettings = false
          updateLogin()
          if startup || (model.showRecords && model.report?.warnings.isEmpty == true) { model.refresh() }
        }
      }
      .sheet(isPresented: $showingIssues) { ToolNotices(issues: issues) }
      .confirmationDialog("只读查看本机授权记录？", isPresented: $recordRequest, titleVisibility: .visible) {
        Button("读取本机记录") { model.requestRecords(true) }
        Button("取消", role: .cancel) {}
      } message: {
        Text("在系统允许的范围内读取当前用户和系统的隐私授权记录，与已安装应用匹配。仅在本机当前会话展示，不保存或更改授权。关闭记录后恢复为用途声明。")
      }
      .confirmationDialog(
        selfLogin == .notRegistered ? "登录时自动打开 TidyBay？" : "停用 TidyBay 的登录启动？",
        isPresented: $loginRequest, titleVisibility: .visible
      ) {
        Button(selfLogin == .notRegistered ? "启用" : "停用") { changeLogin() }
        Button("取消", role: .cancel) {}
      } message: {
        Text("只更改 TidyBay 主应用的登录项。废纸篓提醒仍由卸载设置单独管理。")
      }
      .alert(
        "系统管理",
        isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
      ) {
        Button("完成") { model.error = nil }
      } message: {
        Text(model.error ?? "")
      }
  }

  private var privacyMenu: some View {
    Menu("隐私与安全性…") {
      Button("打开隐私与安全性") { openSettings("") }
      Divider()
      ForEach(Self.destinations, id: \.key) { target in
        Button(target.title) { openSettings(target.key) }
      }
    }.fixedSize()
  }
  private static let destinations: [(title: String, key: String)] = [
    ("完全磁盘访问权限", "Privacy_AllFiles"), ("文件与文件夹", "Privacy_FilesAndFolders"),
    ("辅助功能", "Privacy_Accessibility"), ("自动化", "Privacy_Automation"),
    ("输入监控", "Privacy_ListenEvent"),
    ("屏幕与系统录音", "Privacy_ScreenCapture"), ("摄像头", "Privacy_Camera"), ("麦克风", "Privacy_Microphone"),
    ("本地网络", "Privacy_LocalNetwork"), ("蓝牙", "Privacy_Bluetooth"),
    ("定位服务", "Privacy_LocationServices"),
    ("照片", "Privacy_Photos"), ("通讯录", "Privacy_Contacts"), ("日历", "Privacy_Calendars"),
    ("提醒事项", "Privacy_Reminders"), ("语音识别", "Privacy_SpeechRecognition"),
  ]
  private func updateLogin() { if startup { selfLogin = SMAppService.mainApp.status } }
  private func changeLogin() {
    do {
      if selfLogin == .enabled || selfLogin == .requiresApproval {
        try SMAppService.mainApp.unregister()
      } else {
        try SMAppService.mainApp.register()
      }
      updateLogin()
      if selfLogin == .requiresApproval { openSettings("") }
      model.refresh()
    } catch {
      updateLogin()
      model.error = error.localizedDescription
    }
  }
  private func openSettings(_ key: String) {
    openedSettings = true
    if startup {
      SMAppService.openSystemSettingsLoginItems()
      return
    }
    let base = "x-apple.systempreferences:com.apple.preference.security"
    let section = key.isEmpty ? "Privacy" : key
    if let url = URL(string: base + "?" + section), NSWorkspace.shared.open(url) { return }
    if let fallback = URL(string: base), NSWorkspace.shared.open(fallback) { return }
    model.error = "请打开“系统设置”中的“隐私与安全性”。"
  }
}
