import SwiftUI

enum DiskColors {
  static let branches: [Color] = [.blue, .teal, .orange, .indigo, .pink, .green, .purple, .cyan]
  static func color(_ rank: Int) -> Color { branches[rank % branches.count] }
  static func fill(_ slice: ArcSlice) -> Color {
    if slice.item == nil { return .secondary.opacity(slice.count == 0 ? 0.38 : 0.22) }
    return color(slice.color).opacity(0.95 - 0.15 * Double(slice.level))
  }
}

struct Rings: View {
  @ObservedObject var run: ScanModel
  let page: DiskPage
  @State private var hovered: Int?

  private var slice: ArcSlice? {
    guard let hovered, page.arcs.indices.contains(hovered) else { return nil }
    return page.arcs[hovered]
  }

  var body: some View {
    VStack(spacing: 12) {
      GeometryReader { proxy in
        let side = min(proxy.size.width, proxy.size.height)
        let layout = RingLayout(side: side)
        ZStack {
          Canvas { context, _ in
            if page.arcs.isEmpty {
              let path = Path(ellipseIn: CGRect(x: 2, y: 2, width: side - 4, height: side - 4))
              context.stroke(path, with: .color(.secondary.opacity(0.2)), lineWidth: 1)
            }
            for (index, arc) in page.arcs.enumerated() {
              let path = layout.sector(arc)
              let active = hovered == index || (arc.item != nil && arc.item?.id == run.target?.id)
              context.fill(path, with: .color(DiskColors.fill(arc)))
              context.stroke(path, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1.5)
              if active {
                context.stroke(path, with: .color(.primary.opacity(0.8)), lineWidth: 2)
              }
            }
          }
          .contentShape(Circle())
          .onContinuousHover { phase in
            let index: Int?
            switch phase {
            case .active(let point): index = layout.hit(point, arcs: page.arcs)
            case .ended: index = nil
            }
            if index != hovered {
              hovered = index
              run.pointed = slice?.item
            }
          }
          .onTapGesture { point in
            guard let index = layout.hit(point, arcs: page.arcs) else { return }
            let arc = page.arcs[index]
            if let item = arc.item {
              run.open(item)
            } else if arc.count > 0 {
              run.openGroup(arc)
            } else {
              run.showSpace = true
            }
          }
          .simultaneousGesture(
            MagnifyGesture().onEnded { event in
              if event.magnification < 0.82 {
                run.up()
              } else if event.magnification > 1.2, let item = slice?.item {
                run.open(item, package: true)
              }
            }
          )
          .onDrag {
            NSItemProvider(object: dragToken(run, slice?.item) as NSString)
          }
          .contextMenu {
            if let item = slice?.item ?? run.selected {
              ItemMenu(run: run, item: item)
            }
          }
          .accessibilityLabel("目录占用旭日图，详细项目见右侧列表")
          Button {
            run.up()
          } label: {
            VStack(spacing: 3) {
              Text(page.folder.id == 0 ? run.name : page.folder.name)
                .font(.caption).lineLimit(1).truncationMode(.middle)
              Text(sizeText(page.folder.bytes(run.metric)))
                .font(.headline).minimumScaleFactor(0.65).lineLimit(1)
              if page.folder.id != 0 || run.hasFilter {
                Image(systemName: "arrow.up").font(.caption)
              }
            }
            .padding(.horizontal, 5)
            .frame(width: layout.hub * 1.93, height: layout.hub * 1.93)
            .contentShape(Circle())
          }
          .buttonStyle(.plain).help("返回上一级")
        }
        .frame(width: side, height: side)
        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
      }
      VStack(spacing: 4) {
        if let item = slice?.item ?? run.target {
          Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
          Text("\(sizeText(item.bytes(run.metric)))\(item.isDirectory ? " · \(item.descendants) 个子项" : "")")
            .foregroundStyle(.secondary)
          let children = page.arcs.compactMap { $0.folder == item.id ? $0.item?.name : nil }
          Text(children.isEmpty ? item.path : children.prefix(3).joined(separator: " · "))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        } else if let slice {
          Text(slice.name).font(.headline)
          Text(sizeText(slice.bytes)).foregroundStyle(.secondary)
        } else {
          Text(page.folder.id == 0 ? run.name : page.folder.name).font(.headline).lineLimit(1)
          Text(page.arcs.isEmpty ? "当前没有可绘制的占用" : "点按扇区查看，点按中心返回")
            .font(.callout).foregroundStyle(.secondary)
        }
      }.frame(height: 64)
    }
    .padding(.horizontal, 16)
    .onChange(of: page.folder.id) { _, _ in hovered = nil }
    .onChange(of: run.metric) { _, _ in hovered = nil }
  }
}

struct RingLayout {
  let center: CGPoint
  let hub, band: CGFloat

  init(side: CGFloat) {
    center = CGPoint(x: side / 2, y: side / 2)
    hub = side * 0.162
    band = max(0, (side / 2 - 2 - hub) / 4)
  }

  func sector(_ slice: ArcSlice) -> Path {
    let inner = hub + CGFloat(slice.level) * band
    let a = Angle.degrees(360 * slice.start - 90)
    let b = Angle.degrees(360 * slice.end - 90)
    var path = Path()
    path.addArc(center: center, radius: inner + band, startAngle: a, endAngle: b, clockwise: false)
    path.addArc(center: center, radius: inner, startAngle: b, endAngle: a, clockwise: true)
    path.closeSubpath()
    return path
  }

  func hit(_ point: CGPoint, arcs: [ArcSlice]) -> Int? {
    let dx = point.x - center.x
    let dy = point.y - center.y
    let radius = hypot(dx, dy)
    guard band > 0, radius >= hub, radius < hub + band * 4 else { return nil }
    let level = Int((radius - hub) / band)
    var fraction = atan2(dx, -dy) / (2 * .pi)
    if fraction < 0 { fraction += 1 }
    return arcs.firstIndex { $0.level == level && fraction >= $0.start && fraction < $0.end }
  }
}

@MainActor
func dragToken(_ run: ScanModel, _ item: DiskItem?) -> String {
  guard let item else { return "" }
  return "\(run.id.uuidString)/\(item.id)"
}
