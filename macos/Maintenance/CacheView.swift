import QuickLook
import SwiftUI

struct CacheView: View {
  @ObservedObject var model: CacheModel
  @State private var issues: [String] = []
  @State private var showIssues = false

  var body: some View {
    VStack(spacing: 0) {
      if let text = model.message {
        notice(text, icon: "info.circle", color: .accentColor) { model.message = nil }
      }
      if let error = model.error {
        notice(error, icon: "exclamationmark.triangle", color: .orange) { model.error = nil }
      }
      if model.busy {
        progress
      } else if let report = model.report {
        results(report)
      } else if let outcome = model.outcome {
        completion(outcome)
      } else {
        VStack(spacing: 12) {
          Text(model.options.description).foregroundStyle(.secondary)
          Button("开始扫描") { model.scan() }.controlSize(.large).buttonStyle(.borderedProminent)
        }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationTitle("缓存清理")
    .toolbar {
      Button {
        model.showOptions = true
      } label: {
        Label("扫描选项", systemImage: "slider.horizontal.3")
      }.help("选择缓存类型和时间范围").disabled(model.busy)
      Button {
        model.scan()
      } label: {
        Label("重新扫描", systemImage: "arrow.clockwise")
      }.help("重新扫描  ⌘R").disabled(model.busy)
      Menu {
        if model.report != nil {
          Button("关闭并释放扫描结果") { model.release() }
          Divider()
        }
        Button("刷新 DNS 缓存…") { model.pendingFlush = .dns }
        Button("刷新磁盘读缓存…") { model.pendingFlush = .disk }
      } label: {
        Label("其他缓存", systemImage: "ellipsis.circle")
      }.disabled(model.busy)
    }
    .sheet(isPresented: $model.showOptions) {
      CacheOptionsSheet(model: model, choices: model.options)
    }
    .sheet(item: $model.details) { group in CacheFileSheet(model: model, group: group) }
    .sheet(isPresented: $model.confirming) { CacheConfirmation(model: model) }
    .sheet(isPresented: $showIssues) {
      VStack(alignment: .leading, spacing: 14) {
        Text("处理记录").font(.title2.bold())
        ScrollView {
          Text(issues.joined(separator: "\n\n")).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Button("检查完全磁盘访问权限") { SystemAction.permissions() }
          Spacer()
          Button("完成") { showIssues = false }.keyboardShortcut(.defaultAction)
        }
      }.padding(20).frame(width: 580, height: 400)
    }
    .alert(item: $model.pendingFlush) { request in
      Alert(
        title: Text(request.title + "？"), message: Text(request.explanation),
        primaryButton: .default(Text("继续授权")) { model.flush(request) },
        secondaryButton: .cancel(Text("取消")))
    }
    .onAppear {
      model.syncRunning()
    }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.didLaunchApplicationNotification)
    ) { _ in
      model.syncRunning()
    }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.didTerminateApplicationNotification)
    ) { _ in
      model.syncRunning()
    }
  }

  private func notice(_ message: String, icon: String, color: Color, close: @escaping () -> Void)
    -> some View
  {
    HStack {
      Label(message, systemImage: icon).textSelection(.enabled)
      Spacer()
      Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
    }.padding(12).background(color.opacity(0.09))
  }

  private var progress: some View {
    VStack(spacing: 15) {
      if model.cleaning, let p = model.progress {
        ProgressView(
          value: Double(min(p.processed, model.selectedCount)),
          total: Double(max(model.selectedCount, 1))
        )
        .frame(width: 280)
        Text("正在移到废纸篓 · \(p.processed) / \(model.selectedCount) 项")
      } else {
        ProgressView()
        Text(model.flushing?.title ?? (model.cleaning ? "正在核对文件…" : "正在扫描缓存…")).font(.headline)
      }
      if model.flushing == nil {
        if let p = model.progress {
          if model.scanning {
            Text("已找到 \(p.processed) 项 · \(sizeText(p.bytes))").monospacedDigit()
          }
          Text((p.current as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(
            .middle
          )
          .foregroundStyle(.secondary).font(.callout)
        }
        Button(model.stopping ? "正在停止…" : "停止") { model.stop() }
          .disabled(model.stopping).keyboardShortcut(.cancelAction)
      }
    }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private func results(_ report: CacheReport) -> some View {
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        Text("找到 \(sizeText(report.bytes)) 缓存").font(.title2.bold())
        Text("\(report.count) 个文件 · \(model.options.description)")
          .lineLimit(2).font(.callout).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      if !report.issues.isEmpty {
        Button {
          issues = report.issues
          showIssues = true
        } label: {
          Label("\(report.restricted) 处受限", systemImage: "exclamationmark.triangle")
        }.help("查看扫描时未能读取的位置").fixedSize()
      }
      Button("扫描选项…") { model.showOptions = true }.fixedSize()
    }.padding(.horizontal, 22).padding(.vertical, 16)
    if report.stopped {
      HStack {
        Label("扫描已停止，部分结果只供查看。", systemImage: "pause.circle")
        Spacer()
        Button("重新扫描") { model.scan() }
      }.padding(12).background(Color.orange.opacity(0.09))
    }
    let groups = model.visible
    let available = groups.filter { !model.isRunning($0) }
    HStack(spacing: 14) {
      TextField("搜索应用、类型或路径", text: $model.query).textFieldStyle(.roundedBorder)
      Picker("排序", selection: $model.sort) {
        ForEach(CacheSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.fixedSize()
    }.padding(.horizontal, 22).padding(.bottom, 12)
    Divider()
    List(groups) { group in
      CacheGroupRow(model: model, group: group)
    }.listStyle(.inset)
      .overlay {
        if groups.isEmpty {
          Text(report.groups.isEmpty ? "本次扫描未找到符合条件的缓存" : "未找到匹配的应用或路径")
            .foregroundStyle(.secondary)
        }
      }
    Divider()
    HStack(spacing: 12) {
      let all =
        !available.isEmpty
        && available.allSatisfy { model.selections[$0.id]?.count(in: $0) == $0.count }
      Button(all ? "取消选择当前结果" : "全选当前结果") { model.selectVisible(!all) }
        .disabled(!model.editable || available.isEmpty)
      Button("清空选择") { model.deselect() }.disabled(model.selections.isEmpty)
      Spacer()
      Text("已选 \(model.selectedCount) 项 · \(sizeText(model.selectedBytes))")
        .monospacedDigit().lineLimit(1)
      Button {
        model.confirming = true
      } label: {
        Label("清理…", systemImage: "trash")
      }
      .buttonStyle(.borderedProminent).disabled(!model.editable || model.selectedCount == 0)
    }.padding(16)
  }

  private func completion(_ result: CacheOutcome) -> some View {
    VStack(spacing: 14) {
      Image(
        systemName: result.stopped
          ? "pause.circle" : (result.failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
      )
      .font(.system(size: 42, weight: .light)).foregroundStyle(.tint)
      Text(result.stopped ? "清理已停止" : "清理结束").font(.title2.bold())
      Text("已将 \(result.moved) 项移到废纸篓 · \(sizeText(result.bytes))")
      Text("跳过 \(result.skipped) 项，失败 \(result.failed) 项。清空废纸篓后才可能释放空间。")
        .multilineTextAlignment(.center).foregroundStyle(.secondary)
      HStack {
        if !result.issues.isEmpty {
          Button("查看处理记录") {
            issues = result.issues
            showIssues = true
          }
        }
        Button("重新扫描") { model.scan() }.buttonStyle(.borderedProminent)
      }
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct CacheGroupRow: View {
  @ObservedObject var model: CacheModel
  let group: CacheGroup

  var body: some View {
    let active = model.isRunning(group)
    let picked = model.selections[group.id]?.count(in: group) ?? 0
    HStack(spacing: 12) {
      if picked > 0 && picked < group.count {
        Button {
          model.choose(group, true)
        } label: {
          Image(systemName: "minus.square.fill").font(.title3)
        }
        .buttonStyle(.borderless).help("已选 \(picked) 项，点按可全选此组")
        .disabled(!model.editable || active)
      } else {
        Toggle(
          group.title,
          isOn: Binding(get: { picked == group.count }, set: { model.choose(group, $0) })
        )
        .labelsHidden().toggleStyle(.checkbox).disabled(!model.editable || active)
      }
      if let app = group.app {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().scaledToFit().frame(
          width: 32, height: 32)
      } else {
        Image(systemName: "folder").font(.title2).frame(width: 32, height: 32).foregroundStyle(
          .secondary)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(group.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Text(group.scope).font(.caption).foregroundStyle(.secondary).fixedSize()
          if active {
            Text("运行中").font(.caption).foregroundStyle(.orange).fixedSize().help("请先退出应用再清理")
          }
        }
        Text(group.displayPath).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(
          .secondary)
      }.help(group.path)
      Spacer(minLength: 0)
      VStack(alignment: .trailing, spacing: 4) {
        Text(sizeText(group.bytes)).monospacedDigit()
        Text("\(group.count) 项 · \(cacheDate(group.modified))").font(.caption).foregroundStyle(
          .secondary)
      }.fixedSize()
      Button("明细") { model.details = group }
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([group.url])
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .buttonStyle(.borderless).help("在访达中显示")
    }.padding(.vertical, 6)
  }
}

private func cacheDate(_ seconds: Int64) -> String {
  Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .numeric, time: .omitted)
}

private struct CacheOptionsSheet: View {
  @ObservedObject var model: CacheModel
  @State var choices: CacheOptions
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section("扫描位置") {
          Toggle("用户和应用缓存", isOn: $choices.user)
          Toggle("浏览器缓存", isOn: $choices.browsers)
          Toggle("系统缓存", isOn: $choices.system)
          Toggle("沙盒应用与共享容器缓存", isOn: $choices.containers)
          Text("容器由 macOS 保护，扫描时可能需要单独授权。").font(.caption).foregroundStyle(.secondary)
        }
        Section("筛选") {
          Toggle("仅显示已识别的应用", isOn: $choices.recognizedOnly)
          Picker("最后修改时间", selection: $choices.days) {
            Text("不限").tag(0)
            Text("7 天前").tag(7)
            Text("30 天前").tag(30)
            Text("90 天前").tag(90)
            Text("1 年前").tag(365)
          }
        }
      }.formStyle(.grouped)
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("开始扫描") {
          dismiss()
          model.scan(choices)
        }
        .keyboardShortcut(.defaultAction).disabled(!choices.valid)
      }.padding(16)
    }.frame(width: 430, height: 460)
  }
}

private struct CacheFileSheet: View {
  @ObservedObject var model: CacheModel
  let group: CacheGroup
  @State private var files: [CacheFile] = []
  @State private var offset = 0
  @State private var failure: String?
  @State private var previewURL: URL?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let active = model.isRunning(group)
    let count = model.selections[group.id]?.count(in: group) ?? 0
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(group.title).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
        Spacer()
        if active { Text("请先退出应用").foregroundStyle(.orange) }
        Button(count == group.count ? "取消全选此组" : "全选此组") {
          model.choose(group, count != group.count)
        }
        .disabled(!model.editable || active)
      }
      Text(group.displayPath).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        .lineLimit(2)
      List(files) { file in
        HStack(spacing: 10) {
          Toggle(
            file.url.lastPathComponent,
            isOn: Binding(
              get: { model.selections[group.id]?.contains(file.id) == true },
              set: { model.choose(group, file: file, $0) }
            )
          ).toggleStyle(.checkbox).labelsHidden().disabled(!model.editable || active)
          VStack(alignment: .leading, spacing: 3) {
            Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            Text((file.path as NSString).abbreviatingWithTildeInPath).font(.caption)
              .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }.help(file.path)
          Spacer()
          Text(cacheDate(file.modified)).foregroundStyle(.secondary).font(.callout).fixedSize()
          Text(sizeText(file.bytes)).monospacedDigit().frame(width: 84, alignment: .trailing)
          Button {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
          } label: {
            Image(systemName: "magnifyingglass")
          }.buttonStyle(.borderless).help("在访达中显示")
        }.padding(.vertical, 4)
          .contextMenu {
            Button("快速查看") { previewURL = file.url }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("拷贝路径") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(file.path, forType: .string)
            }
          }
      }.listStyle(.inset).id(offset).overlay {
        if let failure {
          Text(failure).foregroundStyle(.orange)
        } else if files.isEmpty {
          ProgressView()
        }
      }
      HStack {
        Text("已选 \(count) / \(group.count) 项").monospacedDigit()
        Spacer()
        if group.count > 100 {
          Button {
            offset -= 100
          } label: {
            Image(systemName: "chevron.left")
          }.disabled(offset == 0).help("上一页")
          Text("\(offset / 100 + 1) / \((group.count + 99) / 100)").monospacedDigit()
          Button {
            offset += 100
          } label: {
            Image(systemName: "chevron.right")
          }
          .disabled(offset + 100 >= group.count).help("下一页")
        }
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 660, height: 490).quickLookPreview($previewURL)
      .task(id: offset) {
        files = []
        failure = nil
        do {
          let page = try await model.files(group, offset: offset)
          if !Task.isCancelled { files = page }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
      }
  }
}

private struct CacheConfirmation: View {
  @ObservedObject var model: CacheModel
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("将 \(model.selectedCount) 个文件移到废纸篓？", systemImage: "trash").font(.title3.bold())
      Text("合计 \(sizeText(model.selectedBytes))。文件夹将保留，应用可能重新生成缓存。")
        .foregroundStyle(.secondary)
      if model.filteredSelectionCount > 0 {
        Text("其中 \(model.filteredSelectionCount) 项不在当前搜索结果中，也将一起移到废纸篓。")
          .foregroundStyle(.orange)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(model.chosen) { group in
            let selection = model.selections[group.id] ?? CacheSelection()
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(group.title).fontWeight(.medium)
                Spacer()
                Text("\(selection.count(in: group)) 项 · \(sizeText(selection.size(in: group)))")
                  .monospacedDigit()
              }
              Text(group.displayPath).font(.caption).foregroundStyle(.secondary).textSelection(
                .enabled)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: 220)
      HStack {
        Spacer()
        Button("取消") { model.confirming = false }.keyboardShortcut(.cancelAction)
        Button("移到废纸篓", role: .destructive) { model.clean() }.disabled(
          model.busy || model.selectedCount == 0)
      }
    }.padding(22).frame(width: 500)
  }
}
