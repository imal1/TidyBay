import SwiftUI

struct CloudAccount: Decodable, Hashable, Identifiable {
  let name, type: String
  var id: String { name }
  var provider: String {
    ["drive": "Google Drive", "dropbox": "Dropbox", "onedrive": "OneDrive", "box": "Box"][type] ?? type
  }
}

private struct Accounts: Decodable {
  let installed: Bool
  let profiles: [CloudAccount]
}

struct CloudSheet: View {
  @ObservedObject var workspace: Workspace
  @Environment(\.dismiss) var dismiss
  @State private var accounts: Accounts?
  @State private var error: String?
  @State private var working = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("扫描云盘").font(.title2.bold())
      Text("使用 rclone 已授权的 Google Drive、Dropbox、OneDrive 或 Box 账号。扫描只获取目录和元数据，容量按服务返回的文件大小统计。")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let error {
        Text(error).foregroundStyle(.red)
      }
      if let accounts, !accounts.profiles.isEmpty {
        List(accounts.profiles) { profile in
          HStack {
            Image(systemName: "cloud")
            Text(profile.name).lineLimit(1)
            Text(profile.provider).foregroundStyle(.secondary)
            Spacer()
            Button("扫描") {
              dismiss()
              workspace.startCloud(profile)
            }
          }.padding(.vertical, 5)
        }
      } else if working {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          accounts?.installed == false ? "需要 rclone" : "未发现已授权的账号",
          systemImage: "cloud",
          description: Text(accounts?.installed == false ? "安装 rclone 或构建带云盘支持的应用后刷新。" : "在 rclone 中添加账号，然后回来刷新。"))
      }
      HStack {
        if accounts?.installed == true,
          let script = Bundle.main.url(forResource: "Connect", withExtension: "command")
        {
          Button("在终端管理账号…") {
            if !NSWorkspace.shared.open(script) { error = "请在终端运行 rclone config" }
          }
        } else {
          Link("rclone 安装说明", destination: URL(string: "https://rclone.org/install/")!)
        }
        Button("刷新") { Task { await load() } }.disabled(working)
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(22).frame(width: 530, height: 360)
    .task { await load() }
  }

  private func load() async {
    guard !working else { return }
    working = true
    error = nil
    defer { working = false }
    do {
      accounts = try await Task.detached(priority: .utility) {
        try DiskAPI.call("accounts")
      }.value
    } catch { self.error = error.localizedDescription }
  }
}
