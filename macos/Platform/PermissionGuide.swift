import SwiftUI

struct PermissionGuide: View {
  @Environment(\.dismiss) private var dismiss
  @AppStorage(DiskAccess.includeProtected) private var includeProtected = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("权限指引", systemImage: "lock.shield").font(.title2.bold())
      Text("只扫描一个文件夹时，可直接用“扫描文件夹…”选择它。macOS 仍可能询问是否允许访问该位置。")
      Button("管理文件与文件夹权限…") { SystemAction.permissions(fullDisk: false) }
      Divider()
      Text("需要更完整的磁盘扫描或应用卸载时").font(.headline)
      Text("1. 打开“系统设置 → 隐私与安全性 → 完全磁盘访问权限”。")
      Text("2. 点“+”添加正在使用的 TidyBay，打开其开关。建议始终从“应用程序”启动同一份应用。")
      HStack {
        Button("打开完全磁盘访问权限…") { SystemAction.permissions() }
        Button("在访达中显示此应用") {
          NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
      }
      Text("3. 按系统提示退出并重新打开 TidyBay，勾选下方选项后重新扫描。")
      Toggle("扫描时包括受保护的位置", isOn: $includeProtected)
      Text("此选项只调整扫描范围，不会授予系统权限。默认跳过桌面、文稿、下载和部分应用数据等位置。管理员授权不能代替隐私权限。")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 540)
  }
}
