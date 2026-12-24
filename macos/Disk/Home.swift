import SwiftUI

struct DiskHome: View {
  @ObservedObject var workspace: Workspace
  @State private var cloud = false
  @AppStorage(DiskAccess.includeProtected) private var includeProtected = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text("磁盘与文件夹").font(.title.bold())
            Text("选择一个磁盘，或将文件夹拖入窗口。").foregroundStyle(.secondary)
          }
          Spacer()
          Button {
            workspace.choose()
          } label: {
            Label("扫描文件夹…", systemImage: "folder.badge.plus")
          }.controlSize(.large).buttonStyle(.borderedProminent)
        }
        HStack(spacing: 8) {
          Label(includeProtected ? "扫描范围包括受保护的位置。" : "整盘扫描默认跳过常见受保护位置。", systemImage: "lock.shield")
            .foregroundStyle(.secondary)
          Button("权限指引…") { workspace.showPermissions = true }.buttonStyle(.link)
        }.font(.callout)
        if !workspace.scans.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("本次扫描").font(.headline)
            VStack(spacing: 0) {
              ForEach(workspace.scans) { run in
                if run.id != workspace.scans.first?.id { Divider() }
                ScanRow(workspace: workspace, run: run)
              }
            }.background(.background, in: RoundedRectangle(cornerRadius: 12))
          }
        }
        VStack(spacing: 0) {
          ForEach(workspace.volumes) { volume in
            if volume.id != workspace.volumes.first?.id { Divider() }
            VolumeRow(volume: volume) { workspace.start(volume.url) }
          }
          if workspace.volumes.isEmpty {
            Text("暂未发现已挂载的磁盘").foregroundStyle(.secondary).padding(24)
          }
        }.background(.background, in: RoundedRectangle(cornerRadius: 12))
        if !workspace.favorites.isEmpty {
          Text("常用文件夹").font(.headline)
          VStack(spacing: 0) {
            ForEach(workspace.favorites, id: \.self) { path in
              if path != workspace.favorites.first { Divider() }
              HStack(spacing: 14) {
                Image(systemName: "folder").font(.title2).foregroundStyle(.secondary)
                Text(path).truncationMode(.middle).lineLimit(1)
                Spacer()
                Button {
                  workspace.pin(path)
                } label: {
                  Image(systemName: "star.fill")
                }.buttonStyle(.borderless).help("取消收藏")
                Button("扫描") { workspace.start(URL(fileURLWithPath: path)) }
              }.padding(16)
            }
          }.background(.background, in: RoundedRectangle(cornerRadius: 12))
        }
      }.padding(30).frame(maxWidth: 960, alignment: .leading)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .navigationTitle("磁盘空间")
    .sheet(isPresented: $cloud) { CloudSheet(workspace: workspace) }
    .toolbar {
      Button {
        cloud = true
      } label: {
        Label("扫描云盘", systemImage: "cloud")
      }
      Button {
        Task { await workspace.refresh() }
      } label: {
        Label("刷新容量", systemImage: "arrow.clockwise")
      }
    }
  }
}

private struct ScanRow: View {
  let workspace: Workspace
  @ObservedObject var run: ScanModel

  var body: some View {
    HStack(spacing: 12) {
      Button {
        workspace.show(run)
      } label: {
        HStack(spacing: 12) {
          Image(systemName: run.isCloud ? "cloud" : (run.volume?.symbol ?? "folder"))
            .font(.title2).frame(width: 28).foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 3) {
            Text(run.name).fontWeight(.medium).lineLimit(1)
            Text(run.isCloud ? "云盘" : run.root.path).lineLimit(1).truncationMode(.middle)
              .foregroundStyle(.secondary).font(.caption)
          }
          Spacer()
          if run.scanning {
            ProgressView().controlSize(.small)
            Text("扫描中")
          } else if run.failure != nil {
            Text("扫描失败").foregroundStyle(.orange)
          } else {
            Text("查看结果").foregroundStyle(.tint)
          }
          Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      Button { workspace.close(run) } label: {
        Image(systemName: "xmark")
      }.buttonStyle(.borderless).disabled(run.busy)
        .help(run.scanning ? "取消扫描" : "关闭并释放结果")
        .accessibilityLabel(run.scanning ? "取消扫描" : "关闭并释放结果")
    }.padding(.horizontal, 16).padding(.vertical, 12)
  }
}

private struct VolumeRow: View {
  let volume: Volume
  let scan: () -> Void
  @State private var details = false
  @State private var physical = false

  var body: some View {
    if #available(macOS 15, *) {
      content.onModifierKeysChanged(mask: .option) { _, flags in physical = flags.contains(.option) }
    } else {
      content
    }
  }

  private var content: some View {
    let fill = physical && volume.total > 0 ? Double(volume.used) / Double(volume.total) : volume.fill
    return HStack(spacing: 18) {
      Image(systemName: volume.symbol).font(.system(size: 26)).foregroundStyle(.secondary)
        .frame(width: 34)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(volume.name).font(.headline).lineLimit(1)
          if volume.readOnly { Image(systemName: "lock").foregroundStyle(.secondary) }
          Spacer()
          Text(
            "\(sizeText(physical ? volume.free : volume.available)) \(physical ? "空闲" : "可用")，共 \(sizeText(volume.total))"
          )
          .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        ProgressView(value: fill)
          .tint(fill > 0.9 ? .orange : (fill < 0.5 ? .green : .accentColor))
          .accessibilityLabel("已用空间")
      }
      Button {
        details = true
      } label: {
        Image(systemName: "info.circle")
      }
      .buttonStyle(.borderless).help("查看容量和 APFS 快照")
      .sheet(isPresented: $details) { SpaceDetails(volume: volume, hidden: nil) }
      Button("扫描", action: scan).controlSize(.large)
    }.padding(20).help("\(volume.url.path)\n物理已用 \(sizeText(volume.used)) · 可回收估算 \(sizeText(volume.purgeable))")
  }
}
