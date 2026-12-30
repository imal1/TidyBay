import AppKit
import SwiftUI

@main
struct ManagementApp: App {
  @StateObject private var workspace = Workspace()
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow
  @AppStorage(AppPlacement.key) private var placement: AppPlacement = .both
  @AppStorage("menuBar.status") private var menuStatus: MenuBarStatus = .icon
  @AppStorage(DiskAccess.includeProtected) private var includeProtected = false
  @AppStorage("useClassicIcon") private var useClassicIcon = false
  @AppStorage("glassMaterial") private var glassMaterialRaw = GlassMaterial.standard.rawValue
  #if arch(arm64)
    @StateObject private var updates = Updates()
  #endif
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  private let classicIcon = NSImage(named: "ClassicIcon")
  private var iconOverride: NSImage? { useClassicIcon ? classicIcon : nil }
  private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "磁盘空间"
  private var glassMaterial: GlassMaterial {
    GlassMaterial(rawValue: glassMaterialRaw) ?? .standard
  }

  private func iconLabel(_ title: String, image: NSImage?) -> some View {
    Label { Text(title) } icon: {
      if let image {
        Image(nsImage: image).renderingMode(.original).resizable().frame(width: 20, height: 20)
      }
    }
  }

  var body: some Scene {
    mainWindow
    MenuBarExtra(isInserted: Binding(
      get: { placement.showsMenuBar },
      set: { inserted in
        guard inserted != placement.showsMenuBar else { return }
        placement = inserted ? .both : .dockOnly
      }
    )) {
      QuickPanel(workspace: workspace)
        .environment(\.glassMaterial, glassMaterial)
    } label: {
      MenuBarLabel(workspace: workspace, status: menuStatus)
    }
    .menuBarExtraStyle(.window)

    Settings {
      Form {
        MenuBarPreferences(placement: $placement, status: $menuStatus)
        Section("外观") {
          Picker("外观材质", selection: $glassMaterialRaw) {
            ForEach(GlassMaterial.allCases) { item in
              Text(item.title).tag(item.rawValue)
            }
          }
          Picker("应用图标", selection: $useClassicIcon) {
            iconLabel("海湾白帆（默认）", image: NSImage(named: "AppIcon")).tag(false)
            if let classicIcon { iconLabel("折纸 T", image: classicIcon).tag(true) }
          }
        }
      }
      .formStyle(.grouped)
      .frame(width: 440, height: 330)
    }
  }

  private var mainWindow: some Scene {
    Window(title, id: "main") {
      Shell(workspace: workspace)
        .environment(\.glassMaterial, glassMaterial)
        .frame(minWidth: 870, minHeight: 580)
        .onAppear { workspace.mainWindowOpen = true }
        .onDisappear { workspace.mainWindowOpen = false }
        .onOpenURL { url in workspace.receiveFile(url) }
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1080, height: 710)
    .onChange(of: placement, initial: true) {
      delegate.apply(placement)
      guard delegate.workspace == nil else { return }
      delegate.workspace = workspace
      workspace.reminders.start(workspace.uninstall)
      // An accessory app may launch without constructing the main window.
      Task { @MainActor in
        if workspace.handleLaunch(CommandLine.arguments) {
          openWindow(id: "main")
        } else if placement == .menuBarOnly {
          dismissWindow(id: "main")
        }
      }
    }
    .onChange(of: useClassicIcon, initial: true) {
      if useClassicIcon && classicIcon == nil { useClassicIcon = false }
      NSApp.applicationIconImage = iconOverride
    }
    .commands {
      CommandGroup(replacing: .sidebar) {
        Button(workspace.sidebarVisible ? "隐藏侧边栏" : "显示侧边栏") {
          withAnimation(.easeInOut(duration: 0.16)) { workspace.sidebarVisible.toggle() }
        }.keyboardShortcut("s", modifiers: [.command, .control])
        Divider()
        Button("磁盘与文件夹") {
          workspace.showDisks()
          openWindow(id: "main")
        }.keyboardShortcut("1")
        Button("应用卸载") {
          workspace.selection = .uninstall
          openWindow(id: "main")
        }.keyboardShortcut("2")
        if workspace.isVisible(.caches) {
          Button("缓存清理") {
            workspace.selection = .caches
            openWindow(id: "main")
          }.keyboardShortcut("3")
        }
        if workspace.isVisible(.visibility) {
          Button("隐藏文件管理") {
            workspace.selection = .visibility
            openWindow(id: "main")
          }.keyboardShortcut("4")
        }
      }
      CommandGroup(replacing: .appInfo) {
        Button("关于\(title)") {
          NSApp.orderFrontStandardAboutPanel(options: iconOverride.map { [.applicationIcon: $0] } ?? [:])
        }
      }
      CommandGroup(after: .appInfo) {
        #if arch(arm64)
          Button("检查更新…") { updates.check() }.disabled(!updates.canCheck)
          Menu("更新设置") {
            Toggle("自动检查更新", isOn: Binding(get: { updates.checks }, set: updates.setChecks))
            Toggle("自动下载更新", isOn: Binding(get: { updates.downloads }, set: updates.setDownloads))
              .disabled(!updates.allowsDownloads)
          }
          Divider()
        #endif
        Button("权限指引…") {
          openWindow(id: "main")
          workspace.showPermissions = true
        }
      }
      CommandMenu("专项工具") {
        ToolVisibilityItems(workspace: workspace)
      }
      CommandMenu("清理选项") {
        Section("磁盘扫描") {
          Toggle("扫描时包括受保护的位置", isOn: $includeProtected)
        }
        if workspace.mainWindowOpen, let run = workspace.active {
          DiskMetricPicker(run: run)
        }
        UninstallOptions(model: workspace.uninstall, reminders: workspace.reminders)
      }
      CommandGroup(replacing: .newItem) {
        Button("扫描文件夹…") {
          openWindow(id: "main")
          workspace.choose()
        }.keyboardShortcut("o")
        if workspace.isVisible(.visibility) {
          Button("添加到隐藏文件管理…") {
            workspace.selection = .visibility
            openWindow(id: "main")
            workspace.visibility.choose()
          }.keyboardShortcut("o", modifiers: [.command, .option])
        }
      }
      UninstallCommands(workspace: workspace, model: workspace.uninstall)
      CommandGroup(after: .toolbar) {
        Button(workspace.active == nil ? "刷新" : "重新扫描当前文件夹") {
          if case .tool(let kind) = workspace.selection {
            workspace.tools.refresh(kind)
          } else if workspace.selection == .caches {
            workspace.caches.scan()
          } else if workspace.selection == .visibility {
            workspace.visibility.refresh()
          } else if workspace.selection == .uninstall {
            workspace.uninstall.refresh()
            workspace.uninstall.recheck()
          } else if let run = workspace.active, let item = run.page?.folder {
            if item.id == 0 { run.rescan() } else { workspace.start(item.url, rescan: true) }
          } else {
            Task { await workspace.refresh() }
          }
        }.keyboardShortcut("r").disabled(!workspace.mainWindowOpen)
        if workspace.mainWindowOpen, let run = workspace.active {
          Button("重新扫描整个位置") { run.rescan() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
          Button("以管理员权限重试受限目录…") { run.confirmAdmin = true }.disabled(run.busy)
          Divider()
          Button("后退") { run.history(previous: true) }.keyboardShortcut("[")
          Button("前进") { run.history(previous: false) }.keyboardShortcut("]")
          Button("上一级") { run.up() }.keyboardShortcut(.upArrow)
          Button("在访达中显示") {
            if let item = run.target { run.reveal(item) }
          }.keyboardShortcut("f", modifiers: [.command, .shift])
          Button("加入或移出待清理") {
            if let item = run.target { run.toggle(item) }
          }.keyboardShortcut(.delete)
          Button("待清理列表") { run.showCollector = true }.keyboardShortcut("k")
        }
      }
    }
  }
}

private struct DiskMetricPicker: View {
  @ObservedObject var run: ScanModel

  var body: some View {
    Picker("统计方式", selection: $run.metric) {
      ForEach(Metric.allCases, id: \.self) { Text($0.label).tag($0) }
    }.pickerStyle(.inline).disabled(run.page == nil)
  }
}

private struct ToolVisibilityItems: View {
  @ObservedObject var workspace: Workspace

  var body: some View {
    Section("在侧边栏显示") {
      item("缓存清理", .caches)
      item("隐藏文件管理", .visibility)
      Divider()
      ForEach(ToolKind.allCases.filter { !$0.inventory }) { kind in
        item(kind.title, .tool(kind))
      }
      Divider()
      ForEach(ToolKind.allCases.filter(\.inventory)) { kind in
        item(kind.title, .tool(kind))
      }
    }
  }

  private func item(_ title: String, _ destination: Destination) -> some View {
    Toggle(title, isOn: Binding(
      get: { workspace.isVisible(destination) },
      set: { workspace.setVisible(destination, $0) }
    ))
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var workspace: Workspace?
  private var placement = AppPlacement.current

  func applicationWillFinishLaunching(_ notification: Notification) {
    apply(placement)
  }

  func apply(_ newPlacement: AppPlacement) {
    placement = newPlacement
    let policy: NSApplication.ActivationPolicy = placement == .menuBarOnly ? .accessory : .regular
    if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    !placement.showsMenuBar
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let workspace, workspace.maintenanceInProgress else { return .terminateNow }
    Task { @MainActor in
      while workspace.maintenanceInProgress { try? await Task.sleep(for: .milliseconds(120)) }
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

struct Shell: View {
  @ObservedObject var workspace: Workspace
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var targeted = false
  @State private var sidebarWidth: CGFloat = 204
  @State private var dragStartWidth: CGFloat?

  private var palette: GlassPalette {
    GlassPalette(scheme: scheme, material: material, reduceTransparency: reduceTransparency)
  }

  private var currentDestination: Destination {
    workspace.selection ?? .disks
  }

  private var headerInfo: (title: String, symbol: String, color: Color) {
    let dest = currentDestination
    let color = palette.iconColor(for: dest)
    switch dest {
    case .overview: return ("本机概览", "desktopcomputer", color)
    case .disks:
      if let run = workspace.active { return (run.name, "chart.pie", color) }
      return ("磁盘空间", "chart.pie", color)
    case .uninstall: return ("应用卸载", "app.dashed", color)
    case .caches: return ("缓存清理", "eraser", color)
    case .visibility: return ("隐藏文件管理", "eye.slash", color)
    case .tool(let kind): return (kind.title, kind.symbol, color)
    }
  }

  var body: some View {
    let effective = material.effective(reduceTransparency: reduceTransparency)
    ZStack {
      GlassWindowBackdrop(dark: scheme == .dark, material: effective)
        .ignoresSafeArea()

      HStack(spacing: 0) {
        if workspace.sidebarVisible {
          SidebarView(workspace: workspace, palette: palette)
            .frame(width: sidebarWidth)
            .background(palette.sidebarTint)
            .overlay(alignment: .trailing) {
              Rectangle()
                .fill(palette.hair)
                .frame(width: 1)
                .overlay {
                  Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { inside in
                      if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                      DragGesture(coordinateSpace: .global)
                        .onChanged { value in
                          let base = dragStartWidth ?? sidebarWidth
                          dragStartWidth = base
                          sidebarWidth = min(265, max(165, base + value.translation.width))
                        }
                        .onEnded { _ in dragStartWidth = nil }
                    )
                }
            }
        }

        VStack(spacing: 0) {
          ContentHeader(
            workspace: workspace,
            palette: palette,
            info: headerInfo
          )
          detailView
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.contentTint)
        }
      }
      .ignoresSafeArea(.container, edges: .top)
    }
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor, lineWidth: 3)
          .padding(8).allowsHitTesting(false)
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      let files = urls.filter { $0.isFileURL }
      workspace.drop(files)
      return !files.isEmpty
    } isTargeted: {
      targeted = $0
    }
    .background(TrashPrompt(workspace: workspace, reminders: workspace.reminders))
    .sheet(isPresented: $workspace.showPermissions) { PermissionGuide() }
    .task {
      await workspace.refresh()
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
        await workspace.refresh()
      }
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
      workspace.reminders.refresh()
      Task { await workspace.refresh() }
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
      workspace.reminders.refresh()
      Task { await workspace.refresh() }
    }
  }

  @ViewBuilder private var detailView: some View {
    switch workspace.selection {
    case .overview:
      Overview(workspace: workspace)
    case .uninstall:
      UninstallView(
        model: workspace.uninstall, reminders: workspace.reminders,
        showPermissions: $workspace.showPermissions)
    case .caches:
      CacheView(model: workspace.caches)
    case .visibility:
      VisibilityView(model: workspace.visibility)
    case .tool(let kind):
      if kind.inventory {
        InventoryView(model: workspace.tools.inventory(kind)).id(kind)
      } else {
        ToolView(model: workspace.tools.model(kind)).id(kind)
      }
    default:
      if let run = workspace.active {
        ScanScreen(workspace: workspace, run: run).id(run.id)
      } else {
        DiskHome(workspace: workspace)
      }
    }
  }
}

private struct SidebarView: View {
  @ObservedObject var workspace: Workspace
  let palette: GlassPalette

  var body: some View {
    VStack(spacing: 0) {
      ZStack {
        WindowDragArea()
        HStack {
          Spacer()
          Button {
            withAnimation(.easeInOut(duration: 0.16)) { workspace.sidebarVisible = false }
          } label: {
            Image(systemName: "sidebar.left")
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(palette.subtitleText)
              .frame(width: 30, height: 30)
          }
          .buttonStyle(.plain)
          .glassPill()
          .help("隐藏侧边栏  ⌃⌘S")
        }
        .padding(.leading, 76)
        .padding(.trailing, 12)
      }
      .frame(height: 46)

      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 2) {
          navRow("本机概览", symbol: "desktopcomputer", destination: .overview)

          HStack {
            Text("工具")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(palette.quietText)
            Spacer()
            Menu {
              ToolVisibilityItems(workspace: workspace)
            } label: {
              Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.quietText)
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("自定侧边栏")
            .help("选择在侧边栏显示的工具")
          }
          .padding(.horizontal, 10)
          .padding(.top, 16)
          .padding(.bottom, 4)

          navRow("磁盘空间", symbol: "chart.pie", destination: .disks)
          navRow("应用卸载", symbol: "app.dashed", destination: .uninstall)
          if workspace.isVisible(.caches) {
            navRow("缓存清理", symbol: "eraser", destination: .caches)
          }
          if workspace.isVisible(.visibility) {
            navRow("隐藏文件管理", symbol: "eye.slash", destination: .visibility)
          }

          let cleanup = workspace.visibleTools.filter { !$0.inventory }
          if !cleanup.isEmpty {
            sectionHeader("专项清理")
            ForEach(cleanup) { kind in
              navRow(kind.title, symbol: kind.symbol, destination: .tool(kind))
            }
          }

          let management = workspace.visibleTools.filter(\.inventory)
          if !management.isEmpty {
            sectionHeader("系统管理")
            ForEach(management) { kind in
              navRow(kind.title, symbol: kind.symbol, destination: .tool(kind))
            }
          }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 20)
      }
    }
  }

  private func sectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(palette.quietText)
      .padding(.horizontal, 10)
      .padding(.top, 16)
      .padding(.bottom, 4)
  }

  private func navRow(_ title: String, symbol: String, destination: Destination) -> some View {
    SidebarRowButton(
      title: title,
      symbol: symbol,
      tint: palette.iconColor(for: destination),
      selected: (workspace.selection ?? .disks) == destination,
      palette: palette
    ) {
      workspace.selection = destination
    }
  }
}

private struct SidebarRowButton: View {
  let title: String
  let symbol: String
  let tint: Color
  let selected: Bool
  let palette: GlassPalette
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(systemName: symbol)
          .font(.system(size: 15, weight: selected ? .semibold : .regular))
          .foregroundStyle(tint)
          .frame(width: 20)
        Text(title)
          .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .frame(height: 34)
      .background(
        selected ? palette.navSelection : (hovered ? palette.hoverFill : .clear),
        in: RoundedRectangle(cornerRadius: 10)
      )
      .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct ContentHeader: View {
  @ObservedObject var workspace: Workspace
  let palette: GlassPalette
  let info: (title: String, symbol: String, color: Color)

  var body: some View {
    ZStack {
      WindowDragArea()
      HStack(spacing: 10) {
        if !workspace.sidebarVisible {
          Spacer().frame(width: 68)
          Button {
            withAnimation(.easeInOut(duration: 0.16)) { workspace.sidebarVisible = true }
          } label: {
            Image(systemName: "sidebar.left")
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(palette.subtitleText)
              .frame(width: 30, height: 30)
          }
          .buttonStyle(.plain)
          .glassPill()
          .help("显示侧边栏  ⌃⌘S")
        }

        if workspace.active != nil {
          Button {
            workspace.showDisks()
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "chevron.backward")
                .font(.system(size: 12, weight: .semibold))
              Text("磁盘列表")
                .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .frame(height: 32)
          }
          .buttonStyle(.plain)
          .glassPill()
          .help("返回磁盘列表，保留这次扫描  ⌘1")
        }

        HStack(spacing: 7) {
          Image(systemName: info.symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(info.color)
          Text(info.title)
            .font(.system(size: 16, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .allowsHitTesting(false)

        Spacer(minLength: 8)

        headerActions
      }
      .padding(.horizontal, 16)
    }
    .frame(height: 46)
    .background(palette.chromeTint)
    .overlay(alignment: .bottom) {
      Rectangle().fill(palette.line).frame(height: 1)
    }
  }

  @ViewBuilder private var headerActions: some View {
    switch workspace.selection ?? .disks {
    case .overview:
      EmptyView()
    case .disks:
      if let run = workspace.active {
        ScanToolbarActions(workspace: workspace, run: run, palette: palette)
      } else {
        ToolbarPillGroup {
          ToolbarIconButton(symbol: "arrow.clockwise", tint: palette.iconBlue, help: "刷新容量  ⌘R") {
            Task { await workspace.refresh() }
          }
        }
      }
    case .uninstall:
      UninstallToolbarActions(model: workspace.uninstall, palette: palette)
    case .caches:
      CacheToolbarActions(model: workspace.caches, palette: palette)
    case .visibility:
      VisibilityToolbarActions(model: workspace.visibility, palette: palette)
    case .tool(let kind):
      if kind.inventory {
        InventoryToolbarActions(model: workspace.tools.inventory(kind), palette: palette)
      } else {
        ToolToolbarActions(model: workspace.tools.model(kind), palette: palette)
      }
    }
  }
}

private struct ToolbarPillGroup<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    HStack(spacing: 2) {
      content
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .glassPill()
  }
}

private struct ToolbarIconButton: View {
  let symbol: String
  var tint: Color? = nil
  var help: String
  var destructiveHover = false
  var disabled = false
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 14.5, weight: .medium))
        .foregroundStyle(
          hovered && destructiveHover
            ? Color.red
            : (tint ?? (hovered ? Color.primary : palette.subtitleText))
        )
        .frame(width: 32, height: 30)
        .background(hovered && !disabled ? palette.hoverFill : .clear, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.38 : 1)
    .onHover { hovered = $0 }
    .help(help)
  }
}

private struct ScanToolbarActions: View {
  @ObservedObject var workspace: Workspace
  @ObservedObject var run: ScanModel
  let palette: GlassPalette

  var body: some View {
    ToolbarPillGroup {
      if workspace.scans.count > 1 {
        Menu {
          ForEach(workspace.scans) { other in
            Button {
              workspace.show(other)
            } label: {
              Label(other.root.path, systemImage: other.id == run.id ? "checkmark" : "folder")
            }
          }
        } label: {
          Image(systemName: "list.bullet")
            .font(.system(size: 14.5, weight: .medium))
            .foregroundStyle(palette.subtitleText)
            .frame(width: 32, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换扫描")
      }
      if run.volume == nil {
        let pinned = workspace.favorites.contains(run.root.path)
        ToolbarIconButton(
          symbol: pinned ? "star.fill" : "star",
          tint: palette.iconOrange,
          help: pinned ? "取消收藏" : "收藏文件夹"
        ) {
          workspace.pin(run.root.path)
        }
      }
      if run.page != nil {
        ToolbarIconButton(
          symbol: "arrow.clockwise",
          tint: palette.iconBlue,
          help: "重新扫描  ⌘R",
          disabled: run.busy
        ) {
          run.rescan()
        }
      }
      ToolbarIconButton(
        symbol: "folder.badge.plus",
        tint: palette.iconBlue,
        help: "扫描文件夹…  ⌘O"
      ) {
        workspace.choose()
      }
      if run.page != nil || run.failure != nil {
        ToolbarIconButton(
          symbol: "xmark.circle",
          help: "关闭扫描并释放结果",
          destructiveHover: true,
          disabled: run.busy
        ) {
          workspace.close(run)
        }
      }
    }
  }
}

private struct UninstallToolbarActions: View {
  @ObservedObject var model: UninstallModel
  let palette: GlassPalette

  var body: some View {
    ToolbarPillGroup {
      ToolbarIconButton(
        symbol: "plus", tint: palette.iconBlue, help: "选择应用、插件或小组件", disabled: model.busy
      ) {
        model.choose()
      }
      ToolbarIconButton(
        symbol: "arrow.clockwise", tint: palette.iconBlue, help: "刷新清单和关联文件  ⌘R",
        disabled: model.busy
      ) {
        model.refresh()
        model.recheck()
      }
      ToolbarIconButton(
        symbol: "slider.horizontal.3", help: "保护列表与智能提醒", disabled: model.busy
      ) {
        model.showSettings = true
      }
    }
  }
}

private struct CacheToolbarActions: View {
  @ObservedObject var model: CacheModel
  let palette: GlassPalette

  var body: some View {
    ToolbarPillGroup {
      ToolbarIconButton(
        symbol: "slider.horizontal.3", help: "选择缓存类型和时间范围", disabled: model.busy
      ) {
        model.showOptions = true
      }
      ToolbarIconButton(
        symbol: "arrow.clockwise", tint: palette.iconBlue, help: "重新扫描  ⌘R",
        disabled: model.busy
      ) {
        model.scan()
      }
      Menu {
        if model.report != nil {
          Button("关闭并释放扫描结果") { model.release() }
          Divider()
        }
        Button("刷新 DNS 缓存…") { model.pendingFlush = .dns }
        Button("刷新磁盘读缓存…") { model.pendingFlush = .disk }
      } label: {
        Image(systemName: "ellipsis.circle")
          .font(.system(size: 14.5, weight: .medium))
          .foregroundStyle(palette.subtitleText)
          .frame(width: 32, height: 30)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .disabled(model.busy)
      .help("其他缓存")
    }
  }
}

private struct VisibilityToolbarActions: View {
  @ObservedObject var model: VisibilityModel
  let palette: GlassPalette

  var body: some View {
    ToolbarPillGroup {
      ToolbarIconButton(
        symbol: "arrow.clockwise", tint: palette.iconBlue, help: "刷新显示状态  ⌘R",
        disabled: model.busy || model.restarting
      ) {
        model.refresh()
      }
    }
  }
}

private struct ToolToolbarActions: View {
  @ObservedObject var model: ToolModel
  let palette: GlassPalette

  var body: some View {
    if model.kind == .browser || model.page != nil || model.result != nil {
      ToolbarPillGroup {
        if model.kind == .browser {
          ToolbarIconButton(symbol: "globe", tint: palette.iconSea, help: "管理 Cookie 和网站数据") {
            model.showBrowserGuide = true
          }
        }
        if model.page != nil || model.result != nil {
          ToolbarIconButton(
            symbol: "slider.horizontal.3", help: "关闭并释放结果，返回扫描选项", disabled: !model.ready
          ) {
            model.close()
          }
          ToolbarIconButton(
            symbol: "arrow.clockwise", tint: palette.iconBlue, help: "重新扫描  ⌘R",
            disabled: !model.canScan
          ) {
            model.scan()
          }
        }
      }
    }
  }
}

private struct InventoryToolbarActions: View {
  @ObservedObject var model: InventoryModel
  let palette: GlassPalette

  var body: some View {
    ToolbarPillGroup {
      ToolbarIconButton(
        symbol: "arrow.clockwise", tint: palette.iconBlue, help: "重新读取  ⌘R",
        disabled: model.loading
      ) {
        model.refresh()
      }
    }
  }
}

private struct Overview: View {
  @ObservedObject var workspace: Workspace
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  private let info = ProcessInfo.processInfo

  var body: some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        VStack(alignment: .leading, spacing: 10) {
          Text("这台 Mac").font(.headline)
          VStack(spacing: 0) {
            infoRow("名称", Host.current().localizedName ?? "Mac")
            Divider().overlay(palette.hair)
            infoRow("系统版本", info.operatingSystemVersionString)
            Divider().overlay(palette.hair)
            infoRow("处理器", "\(info.processorCount) 个逻辑核心")
            Divider().overlay(palette.hair)
            infoRow(
              "内存",
              ByteCountFormatter.string(
                fromByteCount: Int64(info.physicalMemory), countStyle: .memory))
          }
          .glassCard(radius: 16)
        }

        VStack(alignment: .leading, spacing: 10) {
          Text("存储").font(.headline)
          VStack(spacing: 0) {
            ForEach(workspace.volumes) { volume in
              infoRow(
                volume.name, "\(sizeText(volume.available)) 可用 / \(sizeText(volume.total))")
              Divider().overlay(palette.hair)
            }
            HStack {
              Button("分析磁盘空间") { workspace.showDisks() }
                .buttonStyle(.link)
              Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
          }
          .glassCard(radius: 16)
        }
      }
      .padding(28)
      .frame(maxWidth: 960, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
  }

  private func infoRow(_ label: String, _ value: String) -> some View {
    HStack {
      Text(label)
      Spacer(minLength: 16)
      Text(value)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.trailing)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }
}
