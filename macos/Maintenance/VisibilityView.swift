import SwiftUI

struct VisibilityView: View {
  @ObservedObject var model: VisibilityModel
  @State private var showErrors = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var palette: GlassPalette {
    GlassPalette(scheme: scheme, material: material, reduceTransparency: reduceTransparency)
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("访达显示").font(.title2.bold())
          Spacer()
          if model.restarting { ProgressView().controlSize(.small) }
          Button("重新启动访达…") { model.request = .restart }.disabled(model.restarting)
        }
        VStack(spacing: 0) {
          switchRow("显示隐藏文件", symbol: "eye", value: model.reveal) {
            model.request = .set(.reveal, $0)
          }
          Divider().overlay(palette.hair).padding(.leading, 48)
          switchRow("隐藏桌面图标", symbol: "desktopcomputer", value: !model.showDesktop) {
            model.request = .set(.desktop, !$0)
          }
        }.glassCard(radius: 14)
          .disabled(model.restarting)
        if let note = model.finderNote {
          Text(note).font(.callout).foregroundStyle(.secondary)
        }
        HStack {
          Text("文件与文件夹").font(.headline)
          Spacer()
          if let note = model.note { Text(note).font(.callout).foregroundStyle(.secondary) }
          if model.result?.undoCount ?? 0 > 0 {
            Button("撤销上次更改") { model.undo() }.disabled(model.busy)
          }
          Button {
            model.choose()
          } label: {
            Label("添加…", systemImage: "plus")
          }.disabled(model.busy)
        }
        Text("拖入文件或文件夹来更改自身的隐藏标记。不会改名或加密，也不会更改子项。")
          .font(.callout).foregroundStyle(.secondary)
        if !model.errors.isEmpty {
          Button {
            showErrors = true
          } label: {
            Label("有 \(model.errors.count) 条处理提示，查看详情", systemImage: "exclamationmark.triangle")
          }.buttonStyle(.link)
        }
      }.padding(.horizontal, 22).padding(.vertical, 18)
      Rectangle().fill(palette.line).frame(height: 1)
      List(model.items, selection: $model.selected) { item in
        HStack(spacing: 12) {
          Image(systemName: item.directory ? "folder" : "doc")
            .font(.title2).foregroundStyle(.secondary).frame(width: 26)
          VStack(alignment: .leading, spacing: 4) {
            Text(item.url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(
              .middle)
            Text((item.path as NSString).abbreviatingWithTildeInPath)
              .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let text = item.disabled {
              Text(text).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
          }
          Spacer(minLength: 0)
          if item.disabled == nil || item.dotted {
            Label(item.label, systemImage: item.dotted || item.hidden ? "eye.slash" : "eye")
              .foregroundStyle(.secondary).fixedSize()
          }
          Button {
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
          } label: {
            Image(systemName: "magnifyingglass")
          }.buttonStyle(.borderless).help("在访达中显示")
        }
        .contentShape(Rectangle())
        .tag(item.id)
        .help(item.path)
        .padding(.vertical, 5)
        .listRowBackground(Color.clear)
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      .disabled(model.busy)
      .overlay {
        if model.busy {
          ProgressView()
        } else if model.items.isEmpty {
          VStack(spacing: 10) {
            Image(systemName: "eye.slash").font(.system(size: 34, weight: .light)).foregroundStyle(
              .secondary)
            Text("将文件或文件夹拖到这里").font(.headline)
            Text("点按“添加…”也可以选到已经隐藏的项目。").foregroundStyle(.secondary)
          }.allowsHitTesting(false)
        }
      }
      Rectangle().fill(palette.line).frame(height: 1)
      HStack(spacing: 12) {
        Text("已选 \(model.selected.count) / \(model.items.count) 项").monospacedDigit()
          .foregroundStyle(.secondary)
        Button("全选") { model.selected = Set(model.items.map(\.id)) }.disabled(model.items.isEmpty)
        Button("移出列表") { model.removeSelected() }.disabled(model.selected.isEmpty)
          .help("只移出当前列表，文件和隐藏标记保持不变")
        Spacer()
        Button {
          model.change(false)
        } label: {
          Label("取消隐藏", systemImage: "eye")
        }
        .disabled(model.changeable(false).isEmpty)
        Button {
          model.change(true)
        } label: {
          Label("隐藏", systemImage: "eye.slash")
        }
        .buttonStyle(.borderedProminent).disabled(model.changeable(true).isEmpty)
      }.disabled(model.busy).padding(16)
    }
    .onAppear { model.refreshFinder() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      model.refreshFinder()
    }
    .confirmationDialog(
      model.request?.title ?? "更改访达显示",
      isPresented: Binding(
        get: { model.request != nil }, set: { if !$0 { model.request = nil } }),
      titleVisibility: .visible,
      presenting: model.request
    ) { request in
      if case .set = request {
        Button("保存并重新启动访达") { model.apply(request, restart: true) }
        Button("仅保存设置") { model.apply(request, restart: false) }
      } else {
        Button("重新启动访达") { model.apply(request, restart: true) }
      }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("重启访达可能关闭窗口。请先完成正在进行的复制或移动操作。")
    }
    .sheet(isPresented: $showErrors) {
      VStack(alignment: .leading, spacing: 14) {
        Text("处理提示").font(.title3.bold())
        ScrollView {
          Text(model.errors.joined(separator: "\n\n")).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Spacer()
          Button("完成") { showErrors = false }.keyboardShortcut(.defaultAction)
        }
      }.padding(20).frame(width: 500, height: 320)
    }
  }

  private func switchRow(
    _ title: String, symbol: String, value: Bool, set: @escaping (Bool) -> Void
  ) -> some View {
    HStack(spacing: 12) {
      Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22)
      Text(title)
      Spacer()
      Toggle(title, isOn: Binding(get: { value }, set: set))
        .toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
    }.padding(.horizontal, 16).padding(.vertical, 11)
  }
}
