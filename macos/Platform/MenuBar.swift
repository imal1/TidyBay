import AppKit
import SwiftUI

enum AppPlacement: String, CaseIterable {
  case both, menuBarOnly, dockOnly

  static let key = "app.placement"
  static var current: Self {
    AppPlacement(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .both
  }

  var showsMenuBar: Bool { self != .dockOnly }
  var title: String {
    switch self {
    case .both: return "菜单栏和程序坞"
    case .menuBarOnly: return "仅在菜单栏显示"
    case .dockOnly: return "仅在程序坞显示"
    }
  }
}

enum MenuBarStatus: String, CaseIterable {
  case icon, available, usedPercent

  var title: String {
    switch self {
    case .icon: return "仅图标"
    case .available: return "可用空间"
    case .usedPercent: return "已用百分比"
    }
  }

  func summary(_ volume: Volume?) -> String? {
    guard let volume, volume.total > 0 else { return nil }
    switch self {
    case .icon: return nil
    case .available: return sizeText(volume.available)
    case .usedPercent: return "\(Int((volume.fill * 100).rounded()))%"
    }
  }
}

struct MenuBarPreferences: View {
  @Binding var placement: AppPlacement
  @Binding var status: MenuBarStatus

  var body: some View {
    Section("菜单栏与程序坞") {
      Picker("图标位置", selection: $placement) {
        ForEach(AppPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Picker("菜单栏简要状态", selection: $status) {
        ForEach(MenuBarStatus.allCases, id: \.self) { Text($0.title).tag($0) }
      }.disabled(!placement.showsMenuBar)
      Text(explanation)
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var explanation: String {
    switch placement {
    case .both: return "点按帆船图标查看启动磁盘和扫描状态。关闭主窗口后，TidyBay 仍在菜单栏运行。"
    case .menuBarOnly: return "隐藏程序坞图标，启动时不打开主窗口。点按菜单栏的帆船图标可打开窗口、调整设置或退出。"
    case .dockOnly: return "关闭最后一个窗口时退出 TidyBay。"
    }
  }
}

struct MenuBarLabel: View {
  @ObservedObject var workspace: Workspace
  let status: MenuBarStatus
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    let summary = status.summary(workspace.startupVolume)
    let refreshInBackground = status != .icon && !workspace.mainWindowOpen
    let center = NSWorkspace.shared.notificationCenter
    HStack(spacing: 4) {
      Image(systemName: "sailboat.fill")
      if let summary { Text(summary).monospacedDigit() }
    }
    .accessibilityLabel(summary.map { "TidyBay，启动磁盘\(status.title) \($0)" } ?? "TidyBay")
    // The login helper defers to this process even when the main window is closed.
    .onReceive(workspace.reminders.$pending) { urls in
      guard !urls.isEmpty, !workspace.mainWindowOpen else { return }
      NSApp.activate()
      openWindow(id: "main")
    }
    .onReceive(center.publisher(for: NSWorkspace.didMountNotification)
      .merge(with: center.publisher(for: NSWorkspace.didUnmountNotification))) { _ in
        if !workspace.mainWindowOpen { workspace.reminders.refresh() }
      }
    .task(id: refreshInBackground) {
      guard refreshInBackground else { return }
      while !Task.isCancelled {
        await workspace.refresh(capacityOnly: true)
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
}

struct QuickPanel: View {
  @ObservedObject var workspace: Workspace
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
        Text("TidyBay").font(.headline)
        Spacer()
        Button {
          dismiss()
          NSApp.activate()
          openSettings()
        } label: {
          Image(systemName: "gearshape").frame(width: 24, height: 24)
        }.buttonStyle(.borderless).help("设置…").accessibilityLabel("设置")
      }
      Button {
        showMain { workspace.showDisks() }
      } label: {
        storageCard(palette)
      }.buttonStyle(.plain).help("查看所有磁盘与扫描任务")

      VStack(spacing: 2) {
        if let run = workspace.active ?? workspace.scans.last {
          QuickScanRow(run: run, tint: palette.iconBlue) {
            showMain { workspace.show(run) }
          }
          Divider().padding(.vertical, 4)
        }
        QuickAction(title: "扫描文件夹…", symbol: "folder.badge.plus", tint: palette.iconBlue) {
          showMain { workspace.choose() }
        }
        if workspace.isVisible(.caches) {
          QuickCacheRow(model: workspace.caches, tint: palette.iconColor(for: .caches)) {
            showMain { workspace.selection = .caches }
          }
        }
        QuickAction(title: "应用卸载", symbol: "app.dashed", tint: palette.iconIris) {
          showMain { workspace.selection = .uninstall }
        }
      }
      Divider()
      HStack {
        Button("打开主窗口") { showMain() }.foregroundStyle(palette.iconBlue)
        Spacer()
        Button("退出 TidyBay") { NSApp.terminate(nil) }.foregroundStyle(.secondary)
      }.buttonStyle(.borderless)
    }
    .foregroundStyle(Color.primary, palette.quietText, palette.quietText.opacity(0.7))
    .padding(16)
    .frame(width: 330)
    .background(Color(hex: palette.barHex, opacity: palette.material == .solid ? 1 : 0.8))
    .task { await workspace.refresh(capacityOnly: true) }
  }

  private func storageCard(_ palette: GlassPalette) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let volume = workspace.startupVolume,
        let percent = MenuBarStatus.usedPercent.summary(volume)
      {
        HStack(spacing: 6) {
          Image(systemName: volume.symbol).foregroundStyle(palette.iconBlue)
          Text(volume.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Spacer()
          Text("已用 \(percent)").foregroundStyle(.secondary).font(.callout)
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        ProgressView(value: volume.fill).tint(volume.fill > 0.9 ? palette.iconOrange : palette.iconBlue)
          .accessibilityHidden(true)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          Text(sizeText(volume.available)).font(.title2.weight(.semibold))
          Text("可用").foregroundStyle(.secondary)
          Spacer()
          Text("共 \(sizeText(volume.total))").font(.callout).foregroundStyle(.secondary)
        }
      } else {
        Label("暂时无法读取启动磁盘容量", systemImage: "internaldrive")
          .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .monospacedDigit()
    .padding(14)
    .background(palette.tileFill, in: RoundedRectangle(cornerRadius: 14))
    .contentShape(Rectangle())
  }

  private func showMain(_ action: () -> Void = {}) {
    dismiss()
    NSApp.activate()
    openWindow(id: "main")
    // Leave a pending confirmation or other sheet attached to its original page.
    guard !NSApp.windows.contains(where: { $0.isVisible && $0.attachedSheet != nil }) else { return }
    action()
  }
}

private struct QuickScanRow: View {
  @ObservedObject var run: ScanModel
  let tint: Color
  let action: () -> Void

  private var progress: String {
    if run.executing { return "正在清理" }
    if let remaining = run.remaining { return "\(remaining) 秒后清理" }
    if run.scanning { return "扫描中" }
    if run.failure != nil { return "扫描失败" }
    if !run.collection.items.isEmpty { return "\(run.collection.items.count) 项待清理" }
    return "查看结果"
  }

  var body: some View {
    QuickAction(title: run.name, symbol: "chart.pie", tint: tint, detail: progress, action: action)
      .help(run.root.path)
  }
}

private struct QuickCacheRow: View {
  @ObservedObject var model: CacheModel
  let tint: Color
  let action: () -> Void

  private var progress: String {
    if model.scanning { return "扫描中" }
    if model.cleaning || model.flushing != nil { return "清理中" }
    if model.error != nil { return "查看提示" }
    if let report = model.report { return report.stopped ? "已停止" : sizeText(report.bytes) }
    if let outcome = model.outcome { return "上次移走 \(sizeText(outcome.bytes))" }
    return "未扫描"
  }

  var body: some View {
    QuickAction(title: "缓存清理", symbol: "eraser", tint: tint, detail: progress, action: action)
  }
}

private struct QuickAction: View {
  let title, symbol: String
  let tint: Color
  var detail: String?
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(systemName: symbol).foregroundStyle(tint).frame(width: 19)
        Text(title).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 4)
        if let detail {
          Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
        }
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 8).frame(height: 32)
      .background(.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}
