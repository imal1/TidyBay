import SwiftUI

private struct ContainerInfo: Decodable {
  struct Sibling: Decodable {
    let name, device: String
    let used: UInt64
  }
  struct Snapshot: Decodable {
    let uuid, name, device: String
    let purgeable, removable: Bool
  }
  let apfs: Bool
  let volumeId: String
  let others: [Sibling]
  let snapshots: [Snapshot]
  let messages: [String]
  let free, total: UInt64?
}

struct SpaceDetails: View {
  let volume: Volume
  let hidden: UInt64?
  @Environment(\.dismiss) private var dismiss
  @State private var info: ContainerInfo?
  @State private var error: String?
  @State private var chosen: ContainerInfo.Snapshot?
  @State private var phrase = ""
  @State private var working = false
  @State private var thin = false
  @State private var gigabytes = 1
  @State private var note: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(volume.name).font(.title2.bold())
      Form {
        Section("磁盘空间") {
          LabeledContent("总容量", value: sizeText(info?.total ?? volume.total))
          LabeledContent("物理空闲", value: sizeText(info?.free ?? volume.free))
          LabeledContent("系统可回收（估算）", value: sizeText(volume.purgeable))
          if let hidden {
            LabeledContent("未归入文件", value: sizeText(hidden))
            Text("包含访问受限的项目、文件系统元数据、快照和同一容器内的其他卷。各项可能重叠，不能直接相加。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        if let info, info.apfs {
          if !info.others.isEmpty {
            Section("共享同一 APFS 容器的其他卷") {
              ForEach(info.others, id: \.device) { other in
                LabeledContent(other.name, value: sizeText(other.used))
              }
            }
          }
          Section("APFS 快照") {
            if info.snapshots.isEmpty { Text("未发现可列出的快照").foregroundStyle(.secondary) }
            ForEach(info.snapshots, id: \.uuid) { snapshot in
              VStack(alignment: .leading, spacing: 6) {
                Text(snapshot.name).lineLimit(1).truncationMode(.middle).help(snapshot.name)
                HStack {
                  Text(snapshot.purgeable ? "可回收" : "受保护")
                    .font(.caption).foregroundStyle(.secondary)
                  Spacer()
                  if snapshot.removable {
                    Button("删除…", role: .destructive) {
                      chosen = snapshot
                      phrase = ""
                    }.disabled(working)
                  }
                }
              }
            }
            if !info.volumeId.isEmpty && info.snapshots.contains(where: { $0.removable }) {
              HStack {
                Picker("请求回收", selection: $gigabytes) {
                  ForEach([1, 5, 10, 20], id: \.self) { size in Text("\(size) GB").tag(size) }
                }
                Button("回收快照…") {
                  phrase = ""
                  thin = true
                }.disabled(working)
              }
            }
            Text("系统管理可回收空间。移除快照会失去对应的本机恢复点。")
              .font(.caption).foregroundStyle(.secondary)
          }
          ForEach(info.messages, id: \.self) { Text($0).foregroundStyle(.secondary) }
        } else if info == nil && error == nil {
          ProgressView().controlSize(.small)
        }
        if let note { Text(note).foregroundStyle(.secondary) }
        if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      }.formStyle(.grouped)
      HStack {
        Button("磁盘工具") { SystemAction.diskUtility() }
        Button("刷新") { Task { await load() } }.disabled(working)
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20).frame(width: 550, height: 525)
    .interactiveDismissDisabled(working)
    .task { await load() }
    .alert("请求回收 \(gigabytes) GB 本地快照空间？", isPresented: $thin) {
      TextField("请输入“回收快照”", text: $phrase)
      Button("请求回收", role: .destructive) {
        let input = phrase
        Task { await load(thinning: gigabytes, confirmation: input) }
      }.disabled(phrase != "回收快照")
      Button("取消", role: .cancel) {}
    } message: {
      Text("时间机器会自行选择此卷上的本地快照并删除，恢复点不可找回。实际回收量由系统决定。")
    }
    .alert(
      "永久删除这个本地快照？",
      isPresented: Binding(
        get: { chosen != nil },
        set: { if !$0 { chosen = nil } }), presenting: chosen
    ) { snapshot in
      TextField("请输入“删除快照”", text: $phrase)
      Button("永久删除", role: .destructive) {
        let input = phrase
        Task { await load(removing: snapshot.uuid, confirmation: input) }
      }.disabled(phrase != "删除快照")
      Button("取消", role: .cancel) {}
    } message: { snapshot in
      Text("\(snapshot.name)\n删除后无法恢复。输入“删除快照”确认。")
    }
  }

  private func load(removing uuid: String? = nil, thinning amount: Int? = nil, confirmation: String = "") async {
    guard !working else { return }
    working = true
    error = nil
    defer { working = false }
    let path = volume.url.path
    let identity = info?.volumeId ?? ""
    note = nil
    do {
      info = try await Task.detached(priority: .utility) {
        if let amount {
          let _: Bool = try DiskAPI.call(
            "thinSnapshots",
            [
              "path": path, "volume": identity, "gigabytes": amount, "confirmation": confirmation,
            ])
        }
        if let uuid {
          let _: Bool = try DiskAPI.call(
            "deleteSnapshot",
            [
              "path": path, "uuid": uuid, "confirmation": confirmation,
            ])
        }
        return try DiskAPI.call("space", ["path": path])
      }.value
      if amount != nil || uuid != nil { note = "请求已完成，系统更新可用容量可能需要一些时间。" }
    } catch {
      self.error = error.localizedDescription
    }
  }
}
