import SwiftUI

struct ItemList: View {
  @ObservedObject var run: ScanModel
  let page: DiskPage

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        TextField(
          "搜索当前目录和子目录",
          text: Binding(
            get: { run.location.search }, set: { run.search($0) }
          )
        )
        .textFieldStyle(.roundedBorder)
        Toggle(
          "大文件",
          isOn: Binding(
            get: { run.location.largest },
            set: { value in
              var entry = run.location
              entry.largest = value
              entry.groupOffset = nil
              entry.offset = 0
              run.navigate(entry)
            }
          )
        ).toggleStyle(.button).help("按大小列出所有层级的文件")
      }.padding(12)
      if let start = run.location.groupOffset {
        HStack {
          Text("已展开其余 \(max(0, page.count - start)) 项").foregroundStyle(.secondary)
          Spacer()
          Button("查看全部") { run.up() }.buttonStyle(.borderless)
        }.padding(.horizontal, 14).padding(.bottom, 10)
      }
      Divider()
      ScrollViewReader { scroll in
        ScrollView {
          LazyVStack(spacing: 1) {
            Color.clear.frame(height: 0).id(-1)
            if page.hidden > 0 && !run.hasFilter && page.offset == 0 {
              Button {
                run.showSpace = true
              } label: {
                HStack {
                  Image(systemName: "circle.dashed")
                  Text("未归入文件的空间")
                  Spacer()
                  Text(sizeText(page.hidden)).monospacedDigit()
                  Image(systemName: "info.circle")
                }.foregroundStyle(.secondary).padding(9).contentShape(Rectangle())
              }.buttonStyle(.plain)
              Divider()
            }
            if page.rows.isEmpty {
              Text(run.hasFilter ? "没有匹配的项目" : "这个目录是空的")
                .foregroundStyle(.secondary).padding(.vertical, 35)
            }
            ForEach(page.rows) { item in
              row(item).id(item.id)
            }
          }.padding(.horizontal, 7)
        }
        .onChange(of: page.folder.id) { _, _ in scroll.scrollTo(-1, anchor: .top) }
        .onChange(of: page.offset) { _, _ in scroll.scrollTo(-1, anchor: .top) }
        .onChange(of: run.selected?.id) { _, id in
          if let id { scroll.scrollTo(id) }
        }
      }
      Divider()
      HStack(spacing: 12) {
        if !run.isCloud, let selected = run.selected {
          Button {
            run.preview(selected)
          } label: {
            Label("快览", systemImage: "eye")
          }
          Button {
            run.reveal(selected)
          } label: {
            Label("访达", systemImage: "folder")
          }
        } else {
          Text("共 \(max(0, page.count - (run.location.groupOffset ?? 0))) 项").foregroundStyle(.secondary)
        }
        Spacer()
        if page.count - (run.location.groupOffset ?? 0) > page.rows.count {
          Button {
            go(max(run.location.groupOffset ?? 0, page.offset - 100))
          } label: {
            Image(systemName: "chevron.left")
          }
          .disabled(page.offset <= (run.location.groupOffset ?? 0)).help("上一页")
          Text(
            "\(page.offset + 1 - (run.location.groupOffset ?? 0))–\(page.offset + page.rows.count - (run.location.groupOffset ?? 0))"
          ).monospacedDigit()
          Button {
            go(page.offset + page.rows.count)
          } label: {
            Image(systemName: "chevron.right")
          }
          .disabled(page.offset + page.rows.count >= page.count).help("下一页")
        }
      }.controlSize(.small).padding(.horizontal, 13).frame(height: 38)
    }.background(.background)
  }

  private func go(_ offset: Int) {
    run.location.offset = offset
    run.load()
  }

  private func row(_ item: DiskItem) -> some View {
    let isSelected = run.selected?.id == item.id
    let active = run.pointed?.id == item.id
    let collected = run.contains(item)
    return HStack(spacing: 8) {
      Button {
        run.open(item)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: item.symbol)
            .foregroundStyle(
              item.incomplete ? .orange : (run.hasFilter ? .secondary : DiskColors.color(item.rank))
            )
            .frame(width: 17)
          VStack(alignment: .leading, spacing: 2) {
            Text(item.name).lineLimit(1).truncationMode(.middle)
              .strikethrough(run.stale.contains(item.id))
            if run.stale.contains(item.id) {
              Text("已变动，请重新扫描").font(.caption).foregroundStyle(.secondary)
            } else if let note = item.note {
              Text(note).foregroundStyle(.secondary).font(.caption)
            } else if run.hasFilter && run.location.groupOffset == nil {
              Text((item.path as NSString).deletingLastPathComponent).font(.caption2)
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
          }
          Spacer(minLength: 2)
          Text(sizeText(item.bytes(run.metric))).monospacedDigit().foregroundStyle(.secondary)
            .font(.callout).fixedSize()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(item.name)
      .accessibilityValue(sizeText(item.bytes(run.metric)))
      .onDrag { NSItemProvider(object: dragToken(run, item) as NSString) }
      Button {
        run.toggle(item)
      } label: {
        Image(systemName: collected ? "checkmark.circle.fill" : "plus.circle")
          .foregroundStyle(collected ? Color.accentColor : Color.secondary)
      }
      .buttonStyle(.plain)
      .disabled(!collected && run.stale.contains(item.id))
      .accessibilityLabel((collected ? "移出待清理 " : "加入待清理 ") + item.name)
      .help(collected ? "移出待清理" : "加入待清理")
    }
    .padding(.horizontal, 8).padding(.vertical, 8)
    .background(
      Color.accentColor.opacity(isSelected ? 0.15 : active ? 0.09 : 0),
      in: RoundedRectangle(cornerRadius: 6)
    )
    .onHover { inside in
      if inside { run.pointed = item } else if run.pointed?.id == item.id { run.pointed = nil }
    }
    .contextMenu { ItemMenu(run: run, item: item) }
    .help("\(item.path)\n占用 \(sizeText(item.allocated)) · 逻辑大小 \(sizeText(item.logical))")
  }
}

struct ItemMenu: View {
  @ObservedObject var run: ScanModel
  let item: DiskItem
  var body: some View {
    if item.canEnter {
      Button(item.package ? "显示包内容" : "进入文件夹") { run.open(item, package: true) }
    }
    if !run.isCloud {
      Button("快速查看") { run.preview(item) }
      Button("在访达中显示") { run.reveal(item) }
    }
    Button("拷贝路径") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(item.path, forType: .string)
    }
    Divider()
    Button(run.contains(item) ? "移出待清理" : "加入待清理") { run.toggle(item) }
  }
}
