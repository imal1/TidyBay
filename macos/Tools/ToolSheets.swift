import SwiftUI

struct ToolNotices: View {
  let issues: [String]
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("处理记录").font(.title2.bold())
      ScrollView {
        Text(issues.joined(separator: "\n\n")).textSelection(.enabled).frame(
          maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Button("查看磁盘访问权限…") { SystemAction.permissions() }
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 560, height: 380)
  }
}

struct ToolPages: View {
  let page: ToolPage
  let load: (Int) -> Void
  var body: some View {
    if page.matches > 100 {
      HStack(spacing: 6) {
        Button {
          load(max(0, page.offset - 100))
        } label: {
          Image(systemName: "chevron.left")
        }.disabled(page.offset == 0).help("上一页")
        Text("\(page.offset/100+1) / \((page.matches+99)/100)").monospacedDigit().fixedSize()
        Button {
          load(page.offset + 100)
        } label: {
          Image(systemName: "chevron.right")
        }.disabled(page.offset + 100 >= page.matches).help("下一页")
      }
    }
  }
}

struct ToolReview: View {
  @ObservedObject var model: ToolModel
  let action: ToolAction
  @State private var agreed = false
  private var warning: String {
    switch action {
    case .sort: return "移到“下载”内的分类文件夹。已有同名文件时保留原件，不覆盖。"
    case .export: return "按应用、账号和原有层级导出到“TidyBay 附件”。原件会保留，已有文件不会覆盖。"
    case .transfer: return "逐个复制并校验，成功后才把原件移到废纸篓。原聊天可能打不开已迁移的附件。"
    case .trash: return model.kind.note
    }
  }
  private var caution: Bool {
    action == .transfer
      || (action == .trash
        && (model.kind == .messenger || model.kind == .leftovers
          || (model.page?.selectedManual ?? 0) > 0))
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "\(action.title) · \(model.page?.selected ?? 0) 项 · \(sizeText(model.page?.selectedBytes ?? 0))"
      )
      .font(.title2.bold()).lineLimit(1)
      Text(warning).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let target = model.destination {
        Text("保存到 \((target.path as NSString).abbreviatingWithTildeInPath)/TidyBay 附件")
          .font(.callout).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
      }
      if let hidden = model.page?.outside, hidden > 0 {
        Label("其中 \(hidden) 项不在当前筛选结果里，也将一起处理。", systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
      if let page = model.reviewed {
        List(page.rows) { item in
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
              Text(item.title).lineLimit(1).truncationMode(.middle)
              Text(item.displayPath).lineLimit(1).truncationMode(.middle).font(.caption)
                .foregroundStyle(.secondary)
            }.help(item.path)
            Spacer()
            Text(sizeText(item.bytes)).monospacedDigit().fixedSize()
          }.padding(.vertical, 4)
        }.id(page.offset).listStyle(.inset)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if caution {
        Toggle("我已核对选中项目，了解移走原件的影响", isOn: $agreed).toggleStyle(.checkbox)
      }
      HStack {
        if let page = model.reviewed { ToolPages(page: page, load: model.reviewPage) }
        Spacer()
        Button("取消") { model.reviewing = nil }.keyboardShortcut(.cancelAction)
        Button(action.title, role: action == .trash || action == .transfer ? .destructive : nil) {
          model.perform()
        }
        .disabled(model.reviewed == nil || (caution && !agreed))
      }
    }.padding(22).frame(width: 580, height: 445)
  }
}

struct BrowserGuide: View {
  private struct Browser: Identifiable {
    let id, title, steps: String
    let settings: String?
    init(_ id: String, _ title: String, _ steps: String, _ settings: String? = nil) {
      self.id = id
      self.title = title
      self.steps = steps
      self.settings = settings
    }
  }
  private static let items: [Browser] = [
    .init("com.apple.Safari", "Safari", "“设置” → “隐私” → “管理网站数据”，按网站移除。浏览历史在“历史记录”菜单单独清除。"),
    .init(
      "com.google.Chrome", "Chrome", "在地址栏打开下方地址，按站点搜索和移除数据。用 ⇧⌘⌫ 选择时间和清理类型。",
      "chrome://settings/content/all"),
    .init(
      "com.microsoft.edgemac", "Edge", "在设置中搜索“所有 Cookie 和站点数据”，或用 ⇧⌘⌫ 选择清理类型。",
      "edge://settings/content/all"),
    .init(
      "org.mozilla.firefox", "Firefox", "在“隐私与安全”中找到 Cookie 和网站数据，点“管理数据”。历史和书签使用同一个数据库。",
      "about:preferences#privacy"),
    .init(
      "com.brave.Browser", "Brave", "在隐私和安全设置中按网站管理数据，也可用 ⇧⌘⌫ 选择清理类型。",
      "brave://settings/content/all"),
    .init(
      "company.thebrowser.Browser", "Arc", "选择目标个人资料，在浏览器内打开网站数据设置。", "arc://settings/content/all"),
  ]
  @Environment(\.dismiss) private var dismiss
  @State private var selected = 0
  @State private var message: String?
  var body: some View {
    let item = Self.items[selected]
    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.id)
    VStack(alignment: .leading, spacing: 16) {
      Text("管理 Cookie 和网站数据").font(.title2.bold())
      Text("Cookie 可能包含登录状态。请在浏览器里选择网站或时间范围，TidyBay 不读取登录凭据。").foregroundStyle(.secondary)
      Picker("浏览器", selection: $selected) {
        ForEach(Self.items.indices, id: \.self) { i in Text(Self.items[i].title).tag(i) }
      }.onChange(of: selected) { _, _ in message = nil }
      Text(item.steps).fixedSize(horizontal: false, vertical: true)
      if let settings = item.settings {
        HStack {
          Text(settings).font(.callout.monospaced()).textSelection(.enabled)
          Spacer()
          Button("拷贝地址") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(settings, forType: .string)
            message = "已拷贝，可粘贴到浏览器地址栏。"
          }
        }
      }
      if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
      if app == nil { Text("未找到此浏览器。").font(.callout).foregroundStyle(.secondary) }
      HStack {
        Button("打开 \(item.title)") {
          if let app {
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
              if let error { DispatchQueue.main.async { message = error.localizedDescription } }
            }
          }
        }.disabled(app == nil)
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 488)
  }
}
