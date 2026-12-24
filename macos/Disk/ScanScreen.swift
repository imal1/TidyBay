import QuickLook
import SwiftUI

struct ScanScreen: View {
  @ObservedObject var workspace: Workspace
  @ObservedObject var run: ScanModel
  @FocusState private var focused: Bool
  @State private var dropTarget = false

  var body: some View {
    Group {
      if let message = run.failure {
        ContentUnavailableView {
          Label("未能完成扫描", systemImage: "exclamationmark.triangle")
        } description: {
          Text(message).textSelection(.enabled)
        } actions: {
          if !run.isCloud {
            Button("权限指引…") { workspace.showPermissions = true }
            Button("管理员重试…") { run.confirmAdmin = true }
          }
          Button("重试") { run.rescan() }
        }
      } else if let page = run.page {
        VStack(spacing: 0) {
          breadcrumb(page)
          Divider()
          HSplitView {
            Rings(run: run, page: page)
              .frame(minWidth: 290, idealWidth: 435, maxWidth: .infinity, maxHeight: .infinity)
              .padding(.vertical, 14)
            ItemList(run: run, page: page)
              .frame(minWidth: 320, idealWidth: 370, maxWidth: .infinity)
          }
          Divider()
          footer(page)
        }
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.space) {
          guard let item = run.target else { return .ignored }
          run.preview(item)
          return .handled
        }
        .onKeyPress(.return) {
          guard let item = run.target else { return .ignored }
          run.open(item, package: true)
          return .handled
        }
        .onKeyPress(.home) {
          run.step(-100)
          return .handled
        }
        .onKeyPress(.end) {
          run.step(100)
          return .handled
        }
        .onKeyPress(.pageDown) {
          run.step(10)
          return .handled
        }
        .onKeyPress(.pageUp) {
          run.step(-10)
          return .handled
        }
        .onKeyPress(.downArrow) {
          run.step(1)
          return .handled
        }
        .onKeyPress(.upArrow) {
          run.step(-1)
          return .handled
        }
        .onKeyPress(.leftArrow) {
          run.up()
          return .handled
        }
        .onKeyPress(.rightArrow) {
          if let item = run.target { run.open(item, package: true) }
          return .handled
        }
        .onKeyPress(.escape) {
          run.selected = nil
          run.pointed = nil
          return .handled
        }
      } else {
        VStack(spacing: 16) {
          ProgressView()
          Text(run.scanning ? "正在扫描 \(run.name)" : "正在整理结果").font(.headline)
          if let progress = run.status?.progress {
            Text("\(progress.totals.files) 个文件 · \(sizeText(progress.totals.allocated))")
              .monospacedDigit()
            Text(progress.current).font(.caption).lineLimit(1)
              .truncationMode(.middle).foregroundStyle(.secondary).frame(maxWidth: 400)
          }
          Button("取消") { workspace.close(run) }
        }
      }
    }
    .navigationTitle(run.name)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await run.refreshVisibleItems() }
    }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Button { workspace.showDisks() } label: {
          Label("磁盘列表", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
        }.help("返回磁盘列表，保留这次扫描  ⌘1")
      }
      ToolbarItemGroup {
        if workspace.scans.count > 1 {
          Menu {
            ForEach(workspace.scans) { other in
              Button {
                workspace.show(other)
              } label: {
                Label(other.isCloud ? other.name : other.root.path,
                      systemImage: other.id == run.id ? "checkmark" : (other.isCloud ? "cloud" : "folder"))
              }
            }
          } label: {
            Label("切换扫描", systemImage: "list.bullet")
          }.help("切换扫描")
        }
        if run.volume == nil && !run.isCloud {
          Button {
            workspace.pin(run.root.path)
          } label: {
            Label("收藏文件夹", systemImage: workspace.favorites.contains(run.root.path) ? "star.fill" : "star")
          }
        }
        if run.page != nil {
          Button {
            run.rescan()
          } label: {
            Label("重新扫描", systemImage: "arrow.clockwise")
          }.disabled(run.busy)
        }
        Button {
          workspace.choose()
        } label: {
          Label("扫描文件夹…", systemImage: "folder.badge.plus")
        }
        if run.page != nil || run.failure != nil {
          Button { workspace.close(run) } label: {
            Label("关闭扫描", systemImage: "xmark.circle")
          }.disabled(run.busy).help("关闭扫描并释放结果")
        }
      }
    }
    .quickLookPreview($run.previewURL)
    .confirmationDialog("以管理员权限重试受限目录？", isPresented: $run.confirmAdmin, titleVisibility: .visible) {
      Button("重新扫描") { run.rescan(administrator: true) }
      Button("取消", role: .cancel) {}
    } message: {
      Text("本次扫描仅为第一个权限不足的目录请求一次管理员只读授权，其他受限目录会跳过。隐私限制请查看“权限指引”。")
    }
    .sheet(isPresented: $run.showCollector) { CollectorSheet(run: run) }
    .sheet(isPresented: $run.showSpace) {
      if let volume = run.volume { SpaceDetails(volume: volume, hidden: run.page?.hidden) }
    }
    .sheet(isPresented: $run.showIssues) { IssueSheet(run: run) }
    .alert(
      "无法完成操作",
      isPresented: Binding(
        get: { run.error != nil && !run.showCollector },
        set: { if !$0 { run.error = nil } })
    ) {
      Button("知道了") { run.error = nil }
    } message: {
      Text(run.error ?? "")
    }
  }

  private func breadcrumb(_ page: DiskPage) -> some View {
    HStack(spacing: 10) {
      Button {
        run.history(previous: true)
      } label: {
        Image(systemName: "chevron.left")
      }
      .disabled(run.back.isEmpty).help("后退")
      Button {
        run.history(previous: false)
      } label: {
        Image(systemName: "chevron.right")
      }
      .disabled(run.forward.isEmpty).help("前进")
      Divider().frame(height: 15)
      if page.trail.count > 2 {
        Menu("…") {
          ForEach(page.trail.dropLast(2)) { folder in
            Button(folder.id == 0 ? run.name : folder.name) { run.navigate(Location(folder: folder.id)) }
          }
        }.fixedSize()
      }
      ForEach(page.trail.suffix(2)) { folder in
        Button(folder.id == 0 ? run.name : folder.name) { run.navigate(Location(folder: folder.id)) }
          .lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
      }
      Text(page.folder.id == 0 ? run.name : page.folder.name)
        .lineLimit(1).truncationMode(.middle).help(page.folder.path)
      Spacer()
      if run.isCloud {
        Label("云端文件大小", systemImage: "cloud").foregroundStyle(.secondary)
      } else {
        Picker("统计方式", selection: $run.metric) {
          ForEach(Metric.allCases, id: \.self) { Text($0.label).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
          .onChange(of: run.metric) { _, _ in
            run.location.offset = 0
            run.location.groupOffset = nil
            run.load()
          }
      }
    }.buttonStyle(.borderless).padding(.horizontal, 18).frame(height: 48)
  }

  private func footer(_ page: DiskPage) -> some View {
    HStack(spacing: 12) {
      Text("\(page.totals.files) 个文件 · \(page.totals.folders) 个文件夹")
        .foregroundStyle(.secondary).lineLimit(1)
      if page.totals.inaccessible > 0 || page.totals.otherMounts > 0 {
        Button {
          run.showIssues = true
        } label: {
          Label(
            "已跳过 \(page.totals.inaccessible + page.totals.otherMounts) 项", systemImage: "exclamationmark.triangle")
        }.buttonStyle(.borderless)
      }
      if run.volume != nil {
        Button {
          run.showSpace = true
        } label: {
          Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless).help("空间与快照")
      }
      Spacer()
      Button {
        run.showCollector = true
      } label: {
        Label(
          run.collection.items.isEmpty
            ? "待清理" : "待清理 \(run.collection.items.count) 项 · \(sizeText(run.collection.allocated))",
          systemImage: "tray")
      }
      .controlSize(.large)
      .overlay { if dropTarget { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2) } }
      .dropDestination(for: String.self) { tokens, _ in
        guard let token = tokens.first else { return false }
        let candidates = page.rows + page.arcs.compactMap(\.item)
        guard let item = candidates.first(where: { dragToken(run, $0) == token }) else { return false }
        if !run.contains(item) { run.toggle(item) }
        return true
      } isTargeted: {
        dropTarget = $0
      }
    }.padding(.horizontal, 18).frame(height: 56)
  }
}
