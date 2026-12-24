import QuickLook
import SwiftUI

struct ToolView: View {
  @ObservedObject var model: ToolModel
  @State private var preview: URL?
  @State private var issues: [String] = []
  @State private var showIssues = false
  @State private var browser = false
  private var kind: ToolKind { model.kind }

  var body: some View {
    VStack(spacing: 0) {
      if let error = model.error {
        HStack {
          Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled).lineLimit(3)
          Spacer()
          Button {
            model.error = nil
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.borderless)
        }.padding(12).background(Color.orange.opacity(0.1))
      }
      if model.busy {
        progress
      } else if let page = model.page {
        results(page)
      } else if let outcome = model.result {
        completed(outcome)
      } else {
        welcome
      }
    }.navigationTitle(kind.title)
      .toolbar {
        if kind == .browser {
          Button {
            browser = true
          } label: {
            Label("管理 Cookie…", systemImage: "globe")
          }.help("管理 Cookie 和网站数据")
        }
        if model.page != nil || model.result != nil {
          Button {
            model.close()
          } label: {
            Label("返回扫描选项", systemImage: "slider.horizontal.3")
          }
          .help("关闭并释放结果，返回扫描选项").disabled(!model.ready)
          Button {
            model.scan()
          } label: {
            Label("重新扫描", systemImage: "arrow.clockwise")
          }
          .help("重新扫描  ⌘R").disabled(!model.canScan)
        }
      }
      .sheet(item: $model.reviewing) { ToolReview(model: model, action: $0) }
      .sheet(isPresented: $showIssues) { ToolNotices(issues: issues) }
      .sheet(isPresented: $browser) { BrowserGuide() }
      .quickLookPreview($preview)
      .onChange(of: model.query) { _, _ in model.filter() }
  }

  private var welcome: some View {
    VStack(spacing: 16) {
      Image(systemName: kind.symbol).font(.system(size: 42, weight: .light)).foregroundStyle(.tint)
      Text(kind.title).font(.title.bold())
      Text(kind.summary).font(.body).foregroundStyle(.secondary)
        .multilineTextAlignment(.center).lineSpacing(3)
        .frame(maxWidth: 450)
      if kind.acceptsFolders {
        locations
      }
      if kind == .duplicates {
        HStack(spacing: 20) {
          Picker("文件大小", selection: $model.minimum) {
            Text("非空文件").tag(UInt64(0))
            Text("至少 1 MB").tag(UInt64(1_000_000))
            Text("至少 10 MB").tag(UInt64(10_000_000))
            Text("至少 100 MB").tag(UInt64(100_000_000))
          }.fixedSize()
          Toggle("包括隐藏项目", isOn: $model.includeHidden).toggleStyle(.checkbox)
        }
      }
      HStack(spacing: 12) {
        if kind == .browser { Button("管理 Cookie…") { browser = true } }
        if kind == .messenger { Button("磁盘访问权限…") { SystemAction.permissions() } }
        Button(kind == .duplicates && model.roots.isEmpty ? "选择查重目录…" : "开始扫描") {
          if kind == .duplicates && model.roots.isEmpty {
            model.chooseFolders()
          } else {
            model.scan()
          }
        }.buttonStyle(.borderedProminent)
      }.controlSize(.large)
      if !kind.acceptsFolders {
        Text("只扫描，不自动清理").font(.callout).foregroundStyle(.secondary)
      }
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var locations: some View {
    VStack(spacing: 8) {
      HStack {
        Text(kind == .messenger ? "其他附件目录（可选）" : (kind == .developer ? "项目目录（可选）" : "查重位置")).font(
          .headline)
        Spacer()
        Button {
          model.chooseFolders()
        } label: {
          Label("添加…", systemImage: "plus")
        }
      }
      if model.roots.isEmpty {
        Label(
          kind == .messenger ? "默认检查本机账号，可添加搬迁后的数据目录" : "拖入一个或多个文件夹",
          systemImage: "folder.badge.plus"
        )
        .foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 62)
        .overlay {
          RoundedRectangle(cornerRadius: 10).stroke(
            .secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(model.roots, id: \.path) { url in
              HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.tint)
                Text((url.path as NSString).abbreviatingWithTildeInPath).lineLimit(1)
                  .truncationMode(.middle).help(url.path)
                Spacer(minLength: 0)
                if kind == .duplicates {
                  if model.roots.first == url {
                    Text("优先保留").font(.caption).foregroundStyle(.secondary)
                  } else {
                    Button("设为优先") { model.prefer(url) }.buttonStyle(.link)
                  }
                }
                Button {
                  model.removeFolder(url)
                } label: {
                  Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.borderless).help("移出扫描范围")
              }
            }
          }.padding(10)
        }.frame(height: min(135, CGFloat(model.roots.count) * 30 + 14)).background(
          .quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
      }
    }.frame(maxWidth: 480)
  }

  private var progress: some View {
    VStack(spacing: 14) {
      if model.performing {
        ProgressView(value: Double(model.percent), total: Double(max(1, model.page?.selected ?? 1)))
          .frame(width: 280)
        Text("\(model.percent) / \(model.page?.selected ?? 0) 项").monospacedDigit()
      } else {
        ProgressView()
      }
      if let p = model.progress, !p.stage.isEmpty {
        Text(p.stage).font(.headline)
        if model.scanning { Text("\(p.count) 项 · \(sizeText(p.bytes))").monospacedDigit() }
        Text((p.current as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(
          .middle
        ).font(.callout).foregroundStyle(.secondary)
      } else {
        Text(model.performing ? "正在重新核对…" : "正在扫描…")
      }
      Button(model.stopping ? "正在停止…" : "停止") { model.stop() }.disabled(model.stopping)
        .keyboardShortcut(.cancelAction)
    }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func present(_ notes: [String]) {
    issues = notes
    showIssues = true
  }

  @ViewBuilder private func results(_ page: ToolPage) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text(kind == .duplicates ? "\(page.groups) 组重复文件" : "找到 \(page.total) 项").font(
            .title2.bold())
          Text("合计 \(sizeText(page.bytes)) · 当前显示 \(page.matches) 项").foregroundStyle(.secondary)
            .font(.callout)
        }
        Spacer()
        if model.updating { ProgressView().controlSize(.small) }
        if !page.issues.isEmpty {
          Button {
            present(page.issues)
          } label: {
            Label("\(page.skipped) 处提示", systemImage: "exclamationmark.triangle")
          }.fixedSize()
        }
        if kind == .browser { Button("Cookie…") { browser = true } }
        Button("扫描选项…") { model.close() }.disabled(!model.ready)
      }
      filters(page)
    }.padding(.horizontal, 18).padding(.vertical, 14)
    Divider()
    List(page.rows) { item in
      ToolItemView(row: item, kind: kind, preview: $preview, change: model.change)
        .disabled(!model.ready)
    }.listStyle(.inset).id(page.offset)
      .overlay {
        if page.rows.isEmpty {
          VStack(spacing: 10) {
            Text(page.total == 0 ? "本次扫描没有找到符合条件的项目" : "没有匹配的项目").foregroundStyle(.secondary)
            if page.total > 0 {
              Button("重置筛选") { model.query = ToolQuery() }
            } else if !page.issues.isEmpty {
              Button("查看扫描记录") { present(page.issues) }
            } else if kind == .messenger {
              Button("检查磁盘访问权限…") { SystemAction.permissions() }
            }
          }
        }
      }
    Divider()
    HStack(spacing: 10) {
      if page.canSelect {
        Button(kind == .duplicates ? "选择多余副本" : "选择可批量处理项") {
          model.change(["kind": "visible", "on": true])
        }
        .help("只影响当前筛选结果，需逐项核对的项目会保留")
      } else if page.selected > page.outside {
        Button("取消当前结果勾选") { model.change(["kind": "visible", "on": false]) }
      }
      Button("清空选择") { model.change(["kind": "clear"]) }.disabled(page.selected == 0)
      Spacer()
      ToolPages(page: page) { model.load($0) }
    }.disabled(!model.ready).padding(.horizontal, 16).padding(.top, 10)
    HStack(spacing: 10) {
      Text("已选 \(page.selected) 项 · \(sizeText(page.selectedBytes))").monospacedDigit().lineLimit(1)
      if page.outside > 0 { Text("含筛选外 \(page.outside) 项").font(.caption).foregroundStyle(.orange) }
      Spacer(minLength: 0)
      HStack(spacing: 8) {
        if kind == .messenger {
          Button("导出…") { model.request(.export) }
          Button("迁移…") { model.request(.transfer) }.disabled(page.exportOnly)
        }
        if kind == .downloads { Button("分类整理…") { model.request(.sort) } }
        Button {
          model.request(.trash)
        } label: {
          Label("移到废纸篓…", systemImage: "trash")
        }
        .buttonStyle(.borderedProminent).disabled(page.exportOnly)
      }.fixedSize().disabled(page.selected == 0 || !model.ready)
    }.padding(.horizontal, 16).padding(.vertical, 12)
  }

  private func filters(_ page: ToolPage) -> some View {
    HStack(spacing: 8) {
      TextField("搜索", text: $model.query.text).textFieldStyle(.roundedBorder)
        .help("搜索名称、来源、账号或路径")
      if page.sources.count > 1 && kind != .developer && kind != .leftovers {
        Picker("来源", selection: $model.query.source) {
          Text(kind == .messenger ? "全部账号" : "全部来源").tag("")
          ForEach(page.sources, id: \.self) { Text($0).tag($0) }
        }.labelsHidden().frame(maxWidth: 148)
      }
      Picker("类型", selection: $model.query.category) {
        Text("全部类型").tag("")
        ForEach(page.categories, id: \.self) { Text($0).tag($0) }
      }.labelsHidden().frame(width: 112)
      Picker("修改时间", selection: $model.query.days) {
        Text("不限时间").tag(0)
        Text("7 天前").tag(7)
        Text("30 天前").tag(30)
        Text("90 天前").tag(90)
        Text("1 年前").tag(365)
      }.labelsHidden().frame(width: 100)
      if kind != .duplicates {
        Picker("排序", selection: $model.query.sort) {
          Text("占用空间").tag("size")
          Text("最早修改").tag("old")
          Text("最近修改").tag("new")
          Text("名称").tag("name")
        }.labelsHidden().frame(width: 102)
      }
    }
  }

  private func completed(_ outcome: ToolOutcome) -> some View {
    VStack(spacing: 14) {
      Image(
        systemName: outcome.stopped
          ? "pause.circle" : (outcome.failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
      ).font(.system(size: 42, weight: .light)).foregroundStyle(.tint)
      Text(outcome.stopped ? "操作已停止" : (model.lastAction?.title ?? "处理") + "结束").font(
        .title2.bold())
      Text("完成 \(outcome.completed) 项 · \(sizeText(outcome.bytes)) · 跳过或失败 \(outcome.failed) 项")
      if model.lastAction == .trash || model.lastAction == .transfer {
        Text("已移走的原件在废纸篓中。实际释放空间取决于共享数据和废纸篓状态。").foregroundStyle(.secondary)
      }
      HStack {
        if !outcome.issues.isEmpty { Button("处理记录") { present(outcome.issues) } }
        if let target = model.destination { Button("查看保存位置") { NSWorkspace.shared.open(target) } }
        if model.lastAction == .sort {
          Button("打开下载目录") {
            NSWorkspace.shared.open(
              FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
          }
        }
        Button("重新扫描") { model.scan() }.buttonStyle(.borderedProminent)
      }
    }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct ToolItemView: View {
  let row: ToolRow
  let kind: ToolKind
  @Binding var preview: URL?
  let change: ([String: Any]) -> Void
  private var canPreview: Bool {
    !row.directory && row.category != "浏览历史" && row.category != "本地模型"
  }
  var body: some View {
    HStack(spacing: 10) {
      Toggle(
        row.title,
        isOn: Binding(
          get: { row.checked }, set: { change(["kind": "one", "id": row.id, "on": $0]) })
      )
      .labelsHidden().toggleStyle(.checkbox).disabled(row.disabled != nil)
      Image(systemName: row.directory ? "folder" : (row.group != nil ? "doc.on.doc" : "doc")).font(
        .title2
      ).foregroundStyle(.secondary).frame(width: 23)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 7) {
          if let group = row.group {
            Text("第 \(group) 组 · \(row.copies) 份").font(.caption).foregroundStyle(.tint).fixedSize()
          }
          Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Text(row.category).font(.caption).foregroundStyle(.secondary).fixedSize()
          if row.manual && row.disabled == nil {
            Text("单独核对").font(.caption).foregroundStyle(.orange).fixedSize()
          }
        }
        Text(row.displayPath).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(
          .secondary)
        if let locked = row.disabled {
          Text(locked).font(.caption).foregroundStyle(.orange).lineLimit(1)
        } else {
          Text(
            row.group != nil
              ? (row.context ? "筛选外 · 供对照 · " : "") + row.reason : row.source + " · " + row.reason
          ).font(.caption)
            .lineLimit(1).foregroundStyle(.secondary)
        }
      }.help(row.path + "\n" + (row.disabled ?? row.reason))
      Spacer(minLength: 0)
      VStack(alignment: .trailing, spacing: 4) {
        Text(sizeText(row.bytes)).monospacedDigit()
        Text(
          Date(timeIntervalSince1970: TimeInterval(row.modified)).formatted(
            date: .numeric, time: .omitted)
        ).font(.caption).foregroundStyle(.secondary)
      }.fixedSize()
      if row.group != nil {
        Button("保留这份") { change(["kind": "keep", "id": row.id]) }
          .buttonStyle(.bordered).help("保留这个文件，只勾选本组中符合筛选条件的其他副本")
      }
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([row.url])
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .buttonStyle(.borderless).help("在访达中显示")
    }.padding(.vertical, 5)
      .contextMenu {
        if canPreview { Button("快速查看") { preview = row.url } }
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
        Button("拷贝路径") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(row.path, forType: .string)
        }
      }
  }
}
