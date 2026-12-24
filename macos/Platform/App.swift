import AppKit
import SwiftUI

@main
struct ManagementApp: App {
  @StateObject private var workspace = Workspace()
  @AppStorage("useClassicIcon") private var useClassicIcon = false
  #if arch(arm64)
    @StateObject private var updates = Updates()
  #endif
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  private let classicIcon = NSImage(named: "ClassicIcon")
  private var iconOverride: NSImage? { useClassicIcon ? classicIcon : nil }
  private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "磁盘空间"

  private func iconLabel(_ title: String, image: NSImage?) -> some View {
    Label { Text(title) } icon: {
      if let image { Image(nsImage: image).renderingMode(.original) }
    }
  }

  var body: some Scene {
    Window(title, id: "main") {
      Shell(workspace: workspace)
        .frame(minWidth: 870, minHeight: 580)
        .onAppear { delegate.workspace = workspace }
        .onOpenURL { url in workspace.receiveFile(url) }
    }
    .defaultSize(width: 1040, height: 690)
    .onChange(of: useClassicIcon, initial: true) {
      if useClassicIcon && classicIcon == nil { useClassicIcon = false }
      NSApp.applicationIconImage = iconOverride
    }
    .commands {
      SidebarCommands()
      UninstallCommands(workspace: workspace, model: workspace.uninstall)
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
        Picker("应用图标", selection: $useClassicIcon) {
          iconLabel("海湾白帆（默认）", image: NSImage(named: "AppIcon")).tag(false)
          if let classicIcon { iconLabel("折纸 T", image: classicIcon).tag(true) }
        }.pickerStyle(.menu)
        Button("权限指引…") { workspace.showPermissions = true }
      }
      CommandMenu("专项工具") {
        Button("缓存清理") { workspace.selection = .caches }.keyboardShortcut("3")
        Button("隐藏文件管理") { workspace.selection = .visibility }.keyboardShortcut("4")
        Divider()
        Menu("显示附加功能") {
          ForEach(ToolKind.optionalTools) { kind in
            Toggle(kind.title, isOn: Binding(
              get: { workspace.enabledExtras.contains(kind) },
              set: { workspace.setExtra(kind, visible: $0) }
            ))
          }
        }
        ForEach(workspace.visibleTools) { kind in
          Button(kind.title) { workspace.selection = .tool(kind) }
        }
        Divider()
        Button("添加文件或文件夹…") {
          workspace.selection = .visibility
          workspace.visibility.choose()
        }.keyboardShortcut("o", modifiers: [.command, .option])
      }
      CommandGroup(replacing: .newItem) {
        Button("扫描文件夹…") { workspace.choose() }.keyboardShortcut("o")
      }
      CommandMenu("磁盘空间") {
        Button("磁盘与文件夹") { workspace.showDisks() }.keyboardShortcut("1")
        Button("刷新当前工具或重扫文件夹") {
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
            if run.isCloud || item.id == 0 { run.rescan() } else { workspace.start(item.url, rescan: true) }
          }
        }.keyboardShortcut("r")
        Button("重新扫描整个位置") { workspace.active?.rescan() }
          .keyboardShortcut("r", modifiers: [.command, .shift])
        Divider()
        Button("以管理员权限重试受限目录…") { workspace.active?.confirmAdmin = true }
          .disabled(workspace.active == nil || workspace.active?.isCloud == true || workspace.active?.busy == true)
        Button("后退") { workspace.active?.history(previous: true) }.keyboardShortcut("[")
        Button("前进") { workspace.active?.history(previous: false) }.keyboardShortcut("]")
        Button("上一级") { workspace.active?.up() }.keyboardShortcut(.upArrow)
        Button("在访达中显示") {
          if let item = workspace.active?.target { workspace.active?.reveal(item) }
        }.keyboardShortcut("f", modifiers: [.command, .shift])
        Button("加入或移出待清理") {
          if let item = workspace.active?.target { workspace.active?.toggle(item) }
        }.keyboardShortcut(.delete)
        Button("待清理列表") { workspace.active?.showCollector = true }.keyboardShortcut("k")
      }
    }
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var workspace: Workspace?
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let workspace, workspace.maintenanceInProgress else { return .terminateNow }
    Task { @MainActor in
      while workspace.maintenanceInProgress { try? await Task.sleep(for: .milliseconds(120)) }
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
  }
}

struct Shell: View {
  @ObservedObject var workspace: Workspace
  @State private var targeted = false

  var body: some View {
    NavigationSplitView {
      List(selection: $workspace.selection) {
        Label("本机概览", systemImage: "desktopcomputer").tag(Destination.overview)
        Section("工具") {
          Label("磁盘空间", systemImage: "chart.pie").tag(Destination.disks)
          Label("应用卸载", systemImage: "app.dashed").tag(Destination.uninstall)
          Label("缓存清理", systemImage: "eraser").tag(Destination.caches)
          Label("隐藏文件管理", systemImage: "eye.slash").tag(Destination.visibility)
        }
        Section("专项清理") {
          ForEach(workspace.visibleTools.filter { !$0.inventory }) { kind in
            Label(kind.title, systemImage: kind.symbol).tag(Destination.tool(kind))
          }
        }
        Section("系统管理") {
          ForEach([ToolKind.startup, .permissions]) { kind in
            Label(kind.title, systemImage: kind.symbol).tag(Destination.tool(kind))
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 155, ideal: 185, max: 265)
    } detail: {
      switch workspace.selection {
      case .overview: Overview(workspace: workspace)
      case .uninstall:
        UninstallView(model: workspace.uninstall, reminders: workspace.reminders, showPermissions: $workspace.showPermissions)
      case .caches: CacheView(model: workspace.caches)
      case .visibility: VisibilityView(model: workspace.visibility)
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
      workspace.reminders.start(workspace.uninstall)
      if CommandLine.arguments.contains("--caches") { workspace.selection = .caches }
      if CommandLine.arguments.contains("--visibility") { workspace.selection = .visibility }
      if CommandLine.arguments.contains("--uninstall") { workspace.selection = .uninstall }
      if let i = CommandLine.arguments.firstIndex(of: "--tool"),
        CommandLine.arguments.indices.contains(i + 1),
        let kind = ToolKind(rawValue: CommandLine.arguments[i + 1]) {
        workspace.setExtra(kind, visible: true, remember: false)
        workspace.selection = .tool(kind)
      }
      if let index = CommandLine.arguments.firstIndex(of: "--scan"),
        CommandLine.arguments.indices.contains(index + 1)
      {
        workspace.start(URL(fileURLWithPath: CommandLine.arguments[index + 1]))
      }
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
}

private struct Overview: View {
  @ObservedObject var workspace: Workspace
  private let info = ProcessInfo.processInfo

  var body: some View {
    Form {
      Section("这台 Mac") {
        LabeledContent("名称", value: Host.current().localizedName ?? "Mac")
        LabeledContent("系统版本", value: info.operatingSystemVersionString)
        LabeledContent("处理器", value: "\(info.processorCount) 个逻辑核心")
        LabeledContent(
          "内存", value: ByteCountFormatter.string(fromByteCount: Int64(info.physicalMemory), countStyle: .memory))
      }
      Section("存储") {
        ForEach(workspace.volumes) { volume in
          LabeledContent(volume.name, value: "\(sizeText(volume.available)) 可用 / \(sizeText(volume.total))")
        }
        Button("分析磁盘空间") { workspace.showDisks() }
      }
    }
    .formStyle(.grouped).navigationTitle("本机概览")
  }
}
