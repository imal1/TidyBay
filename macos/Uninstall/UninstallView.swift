import QuickLook
import SwiftUI

struct UninstallView: View {
  @ObservedObject var model: UninstallModel
  @ObservedObject var reminders: TrashReminders
  @Binding var showPermissions: Bool
  @AppStorage(DiskAccess.includeProtected) private var includeProtected = false
  @State private var previewURL: URL?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var palette: GlassPalette {
    GlassPalette(scheme: scheme, material: material, reduceTransparency: reduceTransparency)
  }

  var body: some View {
    HStack(spacing: 0) {
      library.frame(width: 256)
      Rectangle().fill(palette.line).frame(width: 1)
      VStack(spacing: 0) {
        if !includeProtected {
          HStack {
            Text("已跳过受保护的应用容器等位置。").foregroundStyle(.secondary)
            Button("权限指引…") { showPermissions = true }.buttonStyle(.link)
          }.font(.callout).padding(.vertical, 8)
          Divider()
        }
        if model.undoCount > 0 || model.message != nil {
          HStack {
            if let message = model.message {
              Label(message, systemImage: "checkmark.circle").lineLimit(2)
            }
            Spacer()
            if model.undoCount > 0 {
              Button("撤销上次卸载") { model.undo() }.disabled(model.busy)
                .help("放回上次移走的 \(model.undoCount) 个项目  ⌘Z")
            }
          }.padding(14).background(.quaternary.opacity(0.5))
          Divider()
        }
        if !model.errors.isEmpty {
          notices(model.errors, title: "部分操作未完成")
        }
        if model.busy || model.inspecting {
          VStack(spacing: 14) {
            ProgressView()
            Text(model.busy ? "正在处理所选项目…" : "正在查找关联文件…")
            if !model.busy { Button("取消") { model.clear() }.keyboardShortcut(.cancelAction) }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = model.preview {
          results(result)
        } else {
          empty
        }
      }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
    }
    .sheet(isPresented: $model.showSettings) {
      UninstallSettings(model: model, reminders: reminders)
    }
    .sheet(isPresented: $model.confirming) { UninstallConfirmation(model: model) }
    .quickLookPreview($previewURL)
    .onAppear { model.refresh() }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.didLaunchApplicationNotification)
    ) { _ in
      model.refreshRunning()
    }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.didTerminateApplicationNotification)
    ) { _ in
      model.refreshRunning()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      model.refreshRunning()
    }
  }

  private var library: some View {
    VStack(spacing: 10) {
      Picker(
        "类型",
        selection: Binding(
          get: { model.kind },
          set: {
            model.clear()
            model.query = ""
            model.kind = $0
          })
      ) {
        ForEach(SoftwareKind.allCases, id: \.self) { Text($0.title).tag($0) }
      }.labelsHidden().pickerStyle(.segmented).padding(.top, 14).padding(.horizontal, 12)
      GlassSearchField(placeholder: "搜索名称或标识符", text: $model.query)
        .padding(.horizontal, 12)
      let apps = model.visible
      List(apps, selection: Binding(get: { model.paths }, set: { model.select($0) })) { app in
        HStack(spacing: 10) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
            .resizable().scaledToFit().frame(width: 30, height: 30)
          VStack(alignment: .leading, spacing: 3) {
            Text(app.name).lineLimit(1).truncationMode(.middle)
            Text(app.subtitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          if let reason = model.reason(app) {
            Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).help(reason)
          } else if model.isRunning(app) {
            Circle().fill(.green).frame(width: 6, height: 6).help("正在运行")
          }
        }
        .padding(.vertical, 4).contentShape(Rectangle()).tag(app.path)
        .listRowBackground(Color.clear)
        .help(
          [app.path, app.identifier, model.reason(app)].compactMap { $0 }.joined(separator: "\n")
        )
        .contextMenu {
          Button("在访达中显示") { reveal(app.url) }
          protection(app)
          if model.isRunning(app) && app.locked == nil {
            Button("请求退出应用") { model.requestQuit(app) }
          }
        }
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      .overlay {
        if apps.isEmpty {
          if model.loading {
            ProgressView().controlSize(.small)
          } else {
            Text(model.query.isEmpty ? "没有可显示的\(model.kind.title)" : "没有匹配项").foregroundStyle(
              .secondary)
          }
        }
      }
      if !model.catalog.warnings.isEmpty {
        notices(model.catalog.warnings, title: "有目录无法读取")
      }
      HStack {
        Text("\(apps.count) 个\(model.kind.title)").foregroundStyle(.secondary)
        if model.loading { ProgressView().controlSize(.mini) }
        Spacer()
        Toggle("显示受保护项", isOn: $model.showProtected).toggleStyle(.checkbox)
      }.font(.caption).padding(.horizontal, 14).padding(.bottom, 12)
    }.disabled(model.busy)
  }

  @ViewBuilder private func protection(_ app: InstalledSoftware) -> some View {
    if app.locked == nil {
      if model.protectedApps[app.key] != nil {
        Button("解除保护") { model.unprotect(app.key) }
      } else {
        Button("加入保护列表") { model.protect(app) }
      }
    }
  }

  private var empty: some View {
    VStack(spacing: 14) {
      Image(systemName: "square.and.arrow.down").font(.system(size: 40, weight: .light))
        .foregroundStyle(.tint)
      Text("将应用拖到这里").font(.title2.weight(.semibold))
      Text("也可以从左侧选择，按住 ⌘ 可多选。").foregroundStyle(.secondary)
      if model.paths.isEmpty {
        Button("选择应用…") { model.choose() }.controlSize(.large)
      } else {
        Button("重新查找") { model.recheck() }
      }
      Text("确认所选项目后才会移到废纸篓。").font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
  }

  @ViewBuilder private func results(_ result: UninstallPreview) -> some View {
    let app = result.apps.first
    HStack(spacing: 12) {
      if result.apps.count == 1, let app {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
          .resizable().scaledToFit().frame(width: 42, height: 42)
        VStack(alignment: .leading, spacing: 4) {
          Text(app.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
          Text(app.trashed ? "已在废纸篓 · 仅查找残留" : (app.identifier.isEmpty ? app.path : app.identifier))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled)
        }.help(app.path)
        Spacer(minLength: 0)
        if model.isRunning(app) && app.locked == nil {
          Button("请求退出") { model.requestQuit(app) }
        }
        if app.locked == nil {
          Menu {
            protection(app)
            Button("在访达中显示") { reveal(app.url) }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).fixedSize().help("应用选项")
        }
      } else {
        Text("已选择 \(result.apps.count) 个软件包").font(.title3.bold())
        Spacer()
      }
      Button {
        model.clear()
      } label: {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless).help("关闭结果")
    }.padding(18)
    Divider()
    if !result.warnings.isEmpty {
      notices(result.warnings, title: "扫描提示")
      Divider()
    }
    if result.items.isEmpty {
      Text("未发现可处理的关联文件").foregroundStyle(.secondary).frame(
        maxWidth: .infinity, maxHeight: .infinity)
    } else {
      List {
        ForEach(result.apps.indices, id: \.self) { owner in
          let rows = result.items.filter { $0.owner == owner }
          if !rows.isEmpty {
            Section {
              ForEach(rows) { item in itemRow(item).listRowBackground(Color.clear) }
            } header: {
              if result.apps.count > 1 { Text(result.apps[owner].name) }
            }
          }
        }
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      Rectangle().fill(palette.line).frame(height: 1)
      selectionFooter
    }
  }

  private func itemRow(_ item: UninstallItem) -> some View {
    HStack(spacing: 10) {
      Toggle(
        item.url.lastPathComponent,
        isOn: Binding(
          get: { model.checked.contains(item.id) },
          set: { on in
            if on { model.checked.insert(item.id) } else { model.checked.remove(item.id) }
          })
      ).labelsHidden().toggleStyle(.checkbox).disabled(item.disabled != nil)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(item.url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Text(item.category).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
        Text(item.displayPath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .truncationMode(.middle)
        if let warning = item.disabled {
          Label(warning, systemImage: "lock").font(.caption).foregroundStyle(.orange)
        } else if !item.suggested {
          Text(item.reason == "标识符匹配" ? "可能包含个人数据，请核对" : item.reason)
            .font(.caption).foregroundStyle(.orange)
        }
      }
      Spacer(minLength: 0)
      Text(item.disabled == nil ? sizeText(item.bytes) : "—")
        .monospacedDigit().foregroundStyle(.secondary).fixedSize()
      Button {
        reveal(item.url)
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .buttonStyle(.borderless).help("在访达中显示")
    }
    .padding(.vertical, 5).help(item.path)
    .contextMenu {
      Button("在访达中显示") { reveal(item.url) }
      Button("快速查看") { previewURL = item.url }
      Button("拷贝路径") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.path, forType: .string)
      }
    }
  }

  private var selectionFooter: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("已选 \(model.selected.count) / \(model.preview?.items.count ?? 0) 项")
        Spacer()
        Text(sizeText(model.total)).monospacedDigit().fontWeight(.medium)
      }
      HStack {
        Button(model.checked == model.selectable ? "取消全选" : "全选") {
          model.checked = model.checked == model.selectable ? [] : model.selectable
        }.disabled(model.selectable.isEmpty)
        Button("恢复建议") { model.checked = model.suggested }.disabled(
          model.checked == model.suggested)
        Spacer()
        Button {
          model.confirming = true
        } label: {
          Label("移到废纸篓…", systemImage: "trash")
        }
        .buttonStyle(.borderedProminent).disabled(model.selected.isEmpty)
      }
    }.padding(16)
  }

  private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

  @ViewBuilder private func notices(_ messages: [String], title: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if messages.count == 1 {
        Label(messages[0], systemImage: "exclamationmark.triangle").lineLimit(3).help(messages[0])
          .textSelection(.enabled)
      } else {
        DisclosureGroup("\(title)（\(messages.count)）") {
          ScrollView {
            Text(messages.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }.frame(maxHeight: 96)
        }
      }
      if messages.contains(where: {
        $0.contains("permitted") || $0.contains("denied") || $0.contains("权限")
      }) {
        Button("检查完全磁盘访问权限") { SystemAction.permissions() }.buttonStyle(.link)
      }
    }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.orange.opacity(0.09))
  }
}

private struct UninstallConfirmation: View {
  @ObservedObject var model: UninstallModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("将 \(model.selected.count) 项移到废纸篓？", systemImage: "trash").font(.title3.bold())
      Text(model.selectedApps.map(\.name).joined(separator: "、")).lineLimit(3)
      Text("合计 \(sizeText(model.total))。请核对下列路径。清空废纸篓后无法撤销。")
        .foregroundStyle(.secondary)
      if !model.selected.contains(where: \.main) {
        Text("本次只移走关联文件，应用本体保持原状。").foregroundStyle(.orange)
      }
      if model.selected.contains(where: { !$0.suggested }) {
        Text("所选项目可能包含个人数据或其他应用共用的文件。").foregroundStyle(.orange)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(model.selected) { item in Text(item.displayPath).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: 200)
      HStack {
        Spacer()
        Button("取消") { model.confirming = false }.keyboardShortcut(.cancelAction)
        Button("移到废纸篓", role: .destructive) { model.remove() }
          .disabled(model.selected.isEmpty || model.busy)
      }
    }.padding(24).frame(width: 490)
  }
}

struct UninstallOptions: View {
  @ObservedObject var model: UninstallModel
  @ObservedObject var reminders: TrashReminders

  var body: some View {
    Section("应用卸载") {
      Toggle("保护正在运行的应用", isOn: $model.protectRunning)
      Toggle("保护 Apple 应用", isOn: $model.protectApple)
      Toggle("显示受保护的项目", isOn: $model.showProtected)
    }.disabled(model.busy || model.confirming)
    Section("智能提醒") {
      Toggle("从访达移除应用后提醒检查残留", isOn: Binding(
        get: { reminders.enabled }, set: reminders.setEnabled
      ))
    }
  }
}

struct UninstallCommands: Commands {
  @ObservedObject var workspace: Workspace
  @ObservedObject var model: UninstallModel
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Button("选择要卸载的应用…") {
        workspace.selection = .uninstall
        openWindow(id: "main")
        model.choose()
      }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model.busy)
    }
    CommandGroup(after: .undoRedo) {
      if workspace.mainWindowOpen && workspace.selection == .uninstall {
        Button("撤销上次卸载") { model.undo() }
          .keyboardShortcut("z").disabled(model.busy || model.undoCount == 0 || model.confirming)
      }
    }
  }
}

struct TrashPrompt: View {
  @ObservedObject var workspace: Workspace
  @ObservedObject var reminders: TrashReminders

  var body: some View {
    Color.clear.frame(width: 0, height: 0).alert(
      "查找已移除应用的关联文件？",
      isPresented: Binding(
        get: { !reminders.pending.isEmpty }, set: { if !$0 { reminders.pending = [] } }),
      presenting: reminders.pending
    ) { urls in
      Button("查找关联文件") { workspace.receive(urls) }
      Button("忽略", role: .cancel) {}
    } message: { urls in
      Text(urls.map(\.lastPathComponent).joined(separator: "、") + " 已移到废纸篓。你可以先检查剩余文件，再决定是否清理。")
    }
  }
}
