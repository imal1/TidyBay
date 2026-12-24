import QuickLook
import SwiftUI

struct CollectorSheet: View {
  @ObservedObject var run: ScanModel
  @Environment(\.dismiss) private var dismiss
  @State private var permanent = false
  @State private var confirmation = ""
  @State private var confirm = false
  @State private var preview: URL?
  private var verb: String { run.isCloud ? "删除云端项目" : (permanent ? "永久删除" : "移到废纸篓") }
  private var irreversible: Bool { run.isCloud || permanent }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("待清理").font(.title2.bold())
        Text("\(run.collection.items.count) 项 · \(sizeText(run.collection.allocated))")
          .foregroundStyle(.secondary)
        Spacer()
        Button("清空列表") { run.clear() }.disabled(run.collection.items.isEmpty || run.busy)
      }
      if run.collection.items.isEmpty {
        ContentUnavailableView(
          "还没有选择项目", systemImage: "tray",
          description: Text("点击列表中的加号，或将扇区拖入待清理列表。"))
      } else {
        List(run.collection.items) { item in
          HStack(spacing: 10) {
            Image(systemName: item.symbol)
            VStack(alignment: .leading) {
              Text(item.name).lineLimit(1).truncationMode(.middle)
              Text(item.path).foregroundStyle(.secondary).font(.caption)
                .lineLimit(1).truncationMode(.middle).help(item.path)
            }
            Spacer()
            Text(sizeText(item.allocated)).monospacedDigit()
            if !run.isCloud {
              Button {
                if run.verified(item) { preview = item.url }
              } label: {
                Image(systemName: "eye")
              }.help("快速查看")
              Button {
                run.reveal(item)
              } label: {
                Image(systemName: "folder")
              }.help("在访达中显示")
            }
            Button {
              run.toggle(item)
            } label: {
              Image(systemName: "xmark.circle")
            }.help("移出列表")
          }.buttonStyle(.borderless).padding(.vertical, 5)
        }.disabled(run.busy)
        if let remaining = run.remaining {
          HStack {
            ProgressView(value: Double(remaining), total: 5)
            Text("\(remaining) 秒后\(verb)").monospacedDigit()
          }
        } else if run.executing {
          ProgressView("正在核对并清理选中的项目…").controlSize(.small)
        } else {
          if !run.isCloud {
            Toggle("永久删除，跳过废纸篓", isOn: $permanent)
              .onChange(of: permanent) { _, _ in confirmation = "" }
          }
          if irreversible {
            TextField("输入“\(verb)”确认", text: $confirmation)
            Text(run.isCloud ? "这会更改云端及同步设备，可能无法恢复。" : "删除后无法从废纸篓恢复。").foregroundStyle(.red)
          } else {
            Text("移到废纸篓后仍占用磁盘。清空废纸篓后，快照或共享数据块仍可能占用空间。")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      HStack {
        Spacer()
        if run.remaining != nil {
          Button("撤销清理") { run.cancelCleanup() }.keyboardShortcut(.cancelAction)
        } else {
          Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(run.executing)
          Button(verb + "…", role: .destructive) { confirm = true }
            .disabled(run.busy || run.collection.items.isEmpty || (irreversible && confirmation != verb))
        }
      }
    }
    .padding(22).frame(width: 610, height: 440)
    .interactiveDismissDisabled(run.busy)
    .onDisappear { if run.remaining != nil { run.cancelCleanup() } }
    .quickLookPreview($preview)
    .confirmationDialog(
      "确认\(verb)这 \(run.collection.items.count) 项？",
      isPresented: $confirm, titleVisibility: .visible
    ) {
      Button(verb, role: .destructive) {
        run.beginCleanup(permanent: permanent, confirmation: confirmation)
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("确认后有 5 秒可以撤销操作。")
    }
    .alert(
      "无法完成清理",
      isPresented: Binding(
        get: { run.error != nil },
        set: { if !$0 { run.error = nil } })
    ) {
      Button("知道了") { run.error = nil }
    } message: {
      Text(run.error ?? "")
    }
  }
}

struct IssueSheet: View {
  @ObservedObject var run: ScanModel
  @Environment(\.dismiss) var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("扫描中跳过的项目").font(.title2.bold())
      if let page = run.page {
        Text("无法读取 \(page.totals.inaccessible) 项，其他挂载点 \(page.totals.otherMounts) 个。其他卷可在磁盘列表单独扫描。")
        List(page.issues) { issue in
          VStack(alignment: .leading) {
            Text(issue.path).textSelection(.enabled)
            Text(issue.message).font(.caption).foregroundStyle(.secondary)
          }
        }
        Text(run.isCloud ? "云端服务未提供大小的项目不会计入总计。" : "最多列出前 128 个读取错误。调整完全磁盘访问权限后，请重新打开应用并扫描。")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        if !run.isCloud {
          Button("打开完全磁盘访问权限") { SystemAction.permissions() }
          Button("管理员重试…") {
            dismiss()
            run.confirmAdmin = true
          }
        }
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 560, height: 400)
  }
}
