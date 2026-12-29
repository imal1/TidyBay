import SwiftUI

struct RGBColor {
  var r, g, b: Double

  init(hex: UInt32) {
    r = Double((hex >> 16) & 0xff) / 255
    g = Double((hex >> 8) & 0xff) / 255
    b = Double(hex & 0xff) / 255
  }

  init(r: Double, g: Double, b: Double) {
    self.r = min(1, max(0, r))
    self.g = min(1, max(0, g))
    self.b = min(1, max(0, b))
  }

  var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
  func color(opacity: Double) -> Color { Color(.sRGB, red: r, green: g, blue: b, opacity: opacity) }

  private static func toLinear(_ c: Double) -> Double {
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
  }

  private static func fromLinear(_ c: Double) -> Double {
    let clamped = max(0, c)
    return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1 / 2.4) - 0.055
  }

  private func toOKLab() -> (L: Double, a: Double, b: Double) {
    let rl = Self.toLinear(r), gl = Self.toLinear(g), bl = Self.toLinear(b)
    let l = cbrt(0.4122214708 * rl + 0.5363325363 * gl + 0.0514459929 * bl)
    let m = cbrt(0.2119034982 * rl + 0.6806995451 * gl + 0.1073969566 * bl)
    let s = cbrt(0.0883024619 * rl + 0.2817188376 * gl + 0.6299787005 * bl)
    return (
      0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    )
  }

  private static func fromOKLab(_ L: Double, _ a: Double, _ b: Double) -> RGBColor {
    let l_ = L + 0.3963377774 * a + 0.2158037573 * b
    let m_ = L - 0.1055613458 * a - 0.0638541728 * b
    let s_ = L - 0.0894841775 * a - 1.2914855480 * b
    let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
    return RGBColor(
      r: fromLinear(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
      g: fromLinear(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
      b: fromLinear(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    )
  }

  func mixSRGB(_ other: RGBColor, _ t: Double) -> RGBColor {
    let k = min(1, max(0, t))
    return RGBColor(r: r + (other.r - r) * k, g: g + (other.g - g) * k, b: b + (other.b - b) * k)
  }

  func mixOKLab(_ other: RGBColor, _ t: Double) -> RGBColor {
    let k = min(1, max(0, t))
    let a = toOKLab(), b = other.toOKLab()
    return Self.fromOKLab(a.L + (b.L - a.L) * k, a.a + (b.a - a.a) * k, a.b + (b.b - a.b) * k)
  }

  func mixOKLCH(_ other: RGBColor, _ t: Double) -> RGBColor {
    let k = min(1, max(0, t))
    let p = toOKLab(), q = other.toOKLab()
    let c1 = hypot(p.a, p.b), c2 = hypot(q.a, q.b)
    var h1 = atan2(p.b, p.a), h2 = atan2(q.b, q.a)
    if c1 < 1e-6 { h1 = h2 }
    if c2 < 1e-6 { h2 = h1 }
    var dh = h2 - h1
    while dh > .pi { dh -= 2 * .pi }
    while dh < -.pi { dh += 2 * .pi }
    let L = p.L + (q.L - p.L) * k
    let C = c1 + (c2 - c1) * k
    let H = h1 + dh * k
    return Self.fromOKLab(L, C * cos(H), C * sin(H))
  }
}

enum DiskColors {
  struct Branch {
    let main, bud, tip: RGBColor
  }

  static let lightBranches: [Branch] = [
    Branch(main: RGBColor(hex: 0x00B79E), bud: RGBColor(hex: 0x78DC35), tip: RGBColor(hex: 0x009FFC)),
    Branch(main: RGBColor(hex: 0x365FF5), bud: RGBColor(hex: 0x1786FF), tip: RGBColor(hex: 0x7444FF)),
    Branch(main: RGBColor(hex: 0xAE39ED), bud: RGBColor(hex: 0x8A42FA), tip: RGBColor(hex: 0xF33AB5)),
    Branch(main: RGBColor(hex: 0xF42E6B), bud: RGBColor(hex: 0xFF339C), tip: RGBColor(hex: 0xFF5645)),
    Branch(main: RGBColor(hex: 0xFF731B), bud: RGBColor(hex: 0xFF542A), tip: RGBColor(hex: 0xFFAC0B)),
    Branch(main: RGBColor(hex: 0xF3A309), bud: RGBColor(hex: 0xFF9309), tip: RGBColor(hex: 0xFFD320)),
    Branch(main: RGBColor(hex: 0xA9C90F), bud: RGBColor(hex: 0xD1D915), tip: RGBColor(hex: 0x8BDA29)),
    Branch(main: RGBColor(hex: 0x24C568), bud: RGBColor(hex: 0x68DB2E), tip: RGBColor(hex: 0x06D99B)),
  ]

  static let darkBranches: [Branch] = [
    Branch(main: RGBColor(hex: 0x14E5BD), bud: RGBColor(hex: 0xAAFF65), tip: RGBColor(hex: 0x25BEFF)),
    Branch(main: RGBColor(hex: 0x507DFF), bud: RGBColor(hex: 0x39ACFF), tip: RGBColor(hex: 0x956BFF)),
    Branch(main: RGBColor(hex: 0xC55DFF), bud: RGBColor(hex: 0xAA74FF), tip: RGBColor(hex: 0xFF65D3)),
    Branch(main: RGBColor(hex: 0xFF477B), bud: RGBColor(hex: 0xFF62AD), tip: RGBColor(hex: 0xFF6757)),
    Branch(main: RGBColor(hex: 0xFF873C), bud: RGBColor(hex: 0xFF7947), tip: RGBColor(hex: 0xFFBE42)),
    Branch(main: RGBColor(hex: 0xFFBF29), bud: RGBColor(hex: 0xFFAB28), tip: RGBColor(hex: 0xFFF355)),
    Branch(main: RGBColor(hex: 0xCAEE3C), bud: RGBColor(hex: 0xF3F653), tip: RGBColor(hex: 0x9CFA55)),
    Branch(main: RGBColor(hex: 0x47EC83), bud: RGBColor(hex: 0x86FB65), tip: RGBColor(hex: 0x43FCC1)),
  ]

  static func branch(_ rank: Int, dark: Bool) -> Branch {
    let table = dark ? darkBranches : lightBranches
    return table[abs(rank) % table.count]
  }

  static func color(_ rank: Int, dark: Bool = false) -> Color {
    branch(rank, dark: dark).main.color
  }

  static func fileSilver(dark: Bool) -> RGBColor {
    RGBColor(hex: dark ? 0xA3AFC0 : 0x8090A5)
  }

  static func smallAlpha(dark: Bool) -> Double { dark ? 0.52 : 0.44 }
  static func ink(dark: Bool) -> RGBColor { RGBColor(hex: dark ? 0xEEF8FF : 0x142F4C) }
  static let petalLight = RGBColor(hex: 0xFFFFFF)
  static let folderLightMix: [Double] = [0.0, 0.05, 0.14, 0.19]
}

struct Rings: View {
  @ObservedObject var run: ScanModel
  let page: DiskPage
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var hovered: Int?
  @State private var hubHovered = false

  private var dark: Bool { scheme == .dark }

  private var slice: ArcSlice? {
    guard let hovered, page.arcs.indices.contains(hovered) else { return nil }
    return page.arcs[hovered]
  }

  private var canGoUp: Bool { page.folder.id != 0 || run.hasFilter }

  private func splitSize(_ bytes: UInt64) -> (String, String) {
    let text = sizeText(bytes)
    let parts = text.split(separator: " ", maxSplits: 1)
    if parts.count == 2 { return (String(parts[0]), String(parts[1])) }
    return (text, "")
  }

  var body: some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    VStack(spacing: 12) {
      GeometryReader { proxy in
        let side = min(proxy.size.width, proxy.size.height)
        let layout = RingLayout(side: side, arcs: page.arcs, dark: dark)
        let activeKey = slice?.item?.id ?? run.target?.id
        let activeBranch: Int? = {
          if let hovered, let g = layout.geometry(for: hovered) { return g.branchColor }
          if let key = activeKey, let g = layout.geometry(itemID: key) { return g.branchColor }
          return nil
        }()
        ZStack {
          Canvas { context, _ in
            if page.arcs.isEmpty {
              let path = Path(ellipseIn: CGRect(x: 4, y: 4, width: side - 8, height: side - 8))
              context.stroke(path, with: .color(palette.line), lineWidth: 1)
              return
            }
            let ink = DiskColors.ink(dark: dark)
            let emphasizing = activeBranch != nil

            // Draw merged small-file short-arc strips first, under their hit sectors.
            for strip in layout.smallStrips {
              let dimmed = emphasizing && strip.branchColor != activeBranch
              context.opacity = dimmed ? 0.80 : 1.0
              context.fill(
                strip.path,
                with: .color(strip.rgb.color(opacity: strip.alpha)),
                style: FillStyle(eoFill: true)
              )
            }

            for geo in layout.sectors {
              let dimmed = emphasizing && geo.branchColor != activeBranch
              let isHot =
                hovered == geo.index
                || (geo.itemID != nil && geo.itemID == activeKey)
              context.opacity = dimmed ? 0.80 : 1.0
              if geo.isTransparentHit {
                if isHot {
                  let hot = geo.rgb.mixOKLab(ink, 0.12)
                  context.fill(
                    geo.path,
                    with: .color(hot.color(opacity: min(1, geo.alpha + 0.36))),
                    style: FillStyle(eoFill: true)
                  )
                }
              } else {
                let fillRGB = isHot ? geo.rgb.mixOKLab(ink, 0.12) : geo.rgb
                context.fill(
                  geo.path,
                  with: .color(fillRGB.color(opacity: geo.alpha)),
                  style: FillStyle(eoFill: true)
                )
              }
            }
            context.opacity = 1.0
          }
          .contentShape(Circle())
          .onContinuousHover { phase in
            let index: Int?
            switch phase {
            case .active(let point): index = layout.hit(point)
            case .ended: index = nil
            }
            if index != hovered {
              hovered = index
              run.pointed = index.flatMap { page.arcs.indices.contains($0) ? page.arcs[$0].item : nil }
            }
          }
          .onTapGesture { point in
            guard let index = layout.hit(point) else { return }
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
            if canGoUp { run.up() }
          } label: {
            let folderName = page.folder.id == 0 ? run.name : page.folder.name
            let (value, unit) = splitSize(page.folder.bytes(run.metric))
            let hubDiameter = max(0, (layout.hub - 3 * layout.scale) * 2)
            ZStack {
              Circle()
                .fill(canGoUp && hubHovered ? palette.hoverFill : .clear)
              VStack(spacing: canGoUp ? 2 : 3) {
                Text(folderName)
                  .font(.system(size: max(10, min(13, layout.hub * 0.21)), weight: .medium))
                  .foregroundStyle(palette.subtitleText)
                  .lineLimit(1)
                  .truncationMode(.middle)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                  Text(value)
                    .font(.system(size: max(14, min(25, layout.hub * 0.42)), weight: .semibold))
                    .monospacedDigit()
                  if !unit.isEmpty {
                    Text(unit)
                      .font(.system(size: max(10, min(13, layout.hub * 0.22)), weight: .medium))
                      .foregroundStyle(palette.subtitleText)
                  }
                }
                .minimumScaleFactor(0.65)
                .lineLimit(1)
                if canGoUp {
                  Image(systemName: "arrow.up")
                    .font(.system(size: max(10, min(13, layout.hub * 0.2)), weight: .medium))
                    .foregroundStyle(hubHovered ? Color.primary : palette.quietText)
                    .padding(.top, 1)
                }
              }
              .padding(.horizontal, 6)
            }
            .frame(width: hubDiameter, height: hubDiameter)
            .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .onHover { hubHovered = $0 }
          .help(canGoUp ? "返回上一级" : (page.folder.id == 0 ? run.name : page.folder.name))
        }
        .frame(width: side, height: side)
        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
      }

      VStack(spacing: 3) {
        if let item = slice?.item ?? run.target {
          Text(item.name)
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
          Text("\(sizeText(item.bytes(run.metric)))\(item.isDirectory ? " · \(item.descendants) 个子项" : "")")
            .font(.system(size: 13))
            .monospacedDigit()
            .foregroundStyle(.secondary)
          let children = page.arcs.compactMap { $0.folder == item.id ? $0.item?.name : nil }
          Text(children.isEmpty ? item.path : children.prefix(3).joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        } else if let slice {
          Text(slice.name).font(.system(size: 14, weight: .semibold))
          Text(sizeText(slice.bytes))
            .font(.system(size: 13))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        } else {
          Text(page.folder.id == 0 ? run.name : page.folder.name)
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
          Text(page.arcs.isEmpty ? "当前没有可绘制的占用" : "点按扇区查看，点按中心返回")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
      .frame(height: 62)
    }
    .padding(.horizontal, 18)
    .onChange(of: page.folder.id) { _, _ in hovered = nil }
    .onChange(of: run.metric) { _, _ in hovered = nil }
  }
}

struct RingLayout {
  struct Sector {
    let index: Int
    let itemID: Int?
    let branchColor: Int
    let startAngle, endAngle: Double
    let inner, outer: CGFloat
    let path: Path
    let rgb: RGBColor
    let alpha: Double
    let isTransparentHit: Bool
  }

  struct SmallStrip {
    let branchColor: Int
    let path: Path
    let rgb: RGBColor
    let alpha: Double
  }

  private struct ParentState {
    let outer: Double
    let leftInset, rightInset: Double
    let start, end: Double
    let branchMid, branchHalf: Double
    let petal: RGBColor
  }

  private static let ringRadii: [[Double]] = [
    [64],
    [78, 198],
    [68, 140, 198],
    [60, 110, 160, 198],
    [55, 91, 128, 166, 198],
  ]
  private static let insets: [Double] = [1.15, 0.92, 0.76, 0.60]
  private static let corners: [Double] = [1.25, 1.0, 0.75, 0.50]

  let side: CGFloat
  let center: CGPoint
  let scale: CGFloat
  let hub: CGFloat
  let sectors: [Sector]
  let smallStrips: [SmallStrip]
  private let byIndex: [Int: Sector]
  private let byItemID: [Int: Sector]

  init(side: CGFloat) {
    self.init(side: side, arcs: [], dark: false)
  }

  init(side: CGFloat, arcs: [ArcSlice], dark: Bool = false) {
    self.side = side
    self.center = CGPoint(x: side / 2, y: side / 2)
    let unitScale = side / 400
    self.scale = unitScale

    let depth = arcs.isEmpty ? 0 : min(4, (arcs.map(\.level).max() ?? 0) + 1)
    let radii = Self.ringRadii[depth]
    self.hub = CGFloat(radii[0]) * unitScale

    guard !arcs.isEmpty, depth > 0 else {
      self.sectors = []
      self.smallStrips = []
      self.byIndex = [:]
      self.byItemID = [:]
      return
    }

    // Group slice indices by (level, folder) preserving original size-descending order.
    struct GroupKey: Hashable { let level, folder: Int }
    var grouped: [GroupKey: [Int]] = [:]
    var order: [GroupKey] = []
    for (idx, slice) in arcs.enumerated() where slice.level < depth {
      let key = GroupKey(level: slice.level, folder: slice.folder)
      if grouped[key] == nil { order.append(key) }
      grouped[key, default: []].append(idx)
    }
    order.sort { $0.level < $1.level }

    var parentStates: [Int: ParentState] = [:]
    var builtSectors: [Sector] = []
    builtSectors.reserveCapacity(arcs.count)
    var builtStrips: [SmallStrip] = []
    let silver = DiskColors.fileSilver(dark: dark)
    let smallAlpha = DiskColors.smallAlpha(dark: dark)

    for key in order {
      let d = key.level
      guard d < radii.count - 1, let indices = grouped[key], !indices.isEmpty else { continue }
      let band = radii[d + 1] - radii[d]
      let parent = d > 0 ? parentStates[key.folder] : nil
      let inner = parent?.outer ?? radii[0]
      let parentLeft = parent?.leftInset ?? Self.insets[0]
      let parentRight = parent?.rightInset ?? Self.insets[0]
      let parentSpan = parent.map { ($0.end - $0.start) * 2 * .pi } ?? (2 * .pi)

      // Check if all siblings at level > 0 are non-directory leaves to allow merged short-arc strip.
      let allLeaves =
        d > 0
        && indices.allSatisfy { idx in
          let s = arcs[idx]
          guard let item = s.item else { return false }
          return !item.isDirectory || item.package
        }
      let smallStart: Int
      if allLeaves {
        smallStart =
          indices.firstIndex { idx in
            let span = (arcs[idx].end - arcs[idx].start) * 2 * .pi
            return span * inner < 9
          } ?? -1
      } else {
        smallStart = -1
      }
      let hasSmallTail = smallStart >= 0 && smallStart < indices.count - 1

      for (k, idx) in indices.enumerated() {
        let slice = arcs[idx]
        let a = slice.start * 2 * .pi
        let b = slice.end * 2 * .pi
        let span = b - a
        guard span > 0 else { continue }

        let isFirst = k == 0
        let isLast = k == indices.count - 1
        let left = isFirst ? parentLeft : Self.insets[d]
        let right = isLast ? parentRight : Self.insets[d]
        let arcLen = span * inner
        let inTail = hasSmallTail && k >= smallStart

        let branchPalette = DiskColors.branch(slice.color, dark: dark)
        let mid = parent?.branchMid ?? ((a + b) / 2)
        let half = max(1e-6, parent?.branchHalf ?? ((b - a) / 2))

        let isDir = slice.item.map { $0.isDirectory && !$0.package } ?? false
        let isNativeGroup = slice.item == nil && slice.count > 0
        let isHiddenSpace = slice.item == nil && slice.count == 0

        let petal: RGBColor
        if isHiddenSpace {
          petal = silver
        } else if d == 0 {
          petal = branchPalette.main
        } else if isDir {
          let pos = ((a + b) / 2 - mid) / half
          let pct = min(100, (abs(pos) * 96 + (d == 2 ? 12 : 5)).rounded()) / 100
          petal = branchPalette.main.mixOKLCH(pos < 0 ? branchPalette.bud : branchPalette.tip, pct)
        } else {
          petal = parent?.petal ?? branchPalette.main
        }

        let reach: Double
        if d == 0 {
          reach = 1.0
        } else if isDir {
          reach = arcLen < 7 ? 0.31 : (arcLen < 14 ? 0.63 : 1.0)
        } else if inTail || isNativeGroup {
          reach = parentSpan * inner < 24 ? 0.23 : 0.36
        } else {
          reach = arcLen < 9 ? 0.40 : (arcLen < 15 ? 0.68 : 1.0)
        }

        let outer = inner + band * reach
        let inside = inner + Self.insets[d]
        let outside = max(inside + 0.5, outer - Self.insets[d])

        if inTail && k == smallStart {
          let tailEnd = arcs[indices.last!].end * 2 * .pi
          let stripPath = Self.arcPath(
            center: center, a: a, b: tailEnd, r: inside, R: outside,
            left: left, right: parentRight, corner: Self.corners[d], scale: unitScale
          )
          builtStrips.append(
            SmallStrip(branchColor: slice.color, path: stripPath, rgb: petal, alpha: smallAlpha))
        }

        let shape =
          inTail
          ? Self.arcPath(
            center: center, a: a, b: b, r: inside, R: outside,
            left: 0, right: 0, corner: 0, scale: unitScale)
          : Self.arcPath(
            center: center, a: a, b: b, r: inside, R: outside,
            left: left, right: right, corner: Self.corners[d], scale: unitScale)

        let displayRGB: RGBColor
        let alpha: Double
        if isHiddenSpace {
          displayRGB = silver
          alpha = dark ? 0.36 : 0.32
        } else if isNativeGroup {
          displayRGB = petal
          alpha = smallAlpha
        } else if inTail {
          displayRGB = petal
          alpha = smallAlpha
        } else if isDir {
          displayRGB = petal.mixSRGB(DiskColors.petalLight, DiskColors.folderLightMix[min(d, 3)])
          alpha = 1.0
        } else {
          let reflection = d == 0 ? 0.40 : (k % 2 == 0 ? 0.12 : 0.21)
          displayRGB = silver.mixOKLab(petal, reflection)
          alpha = 1.0
        }

        builtSectors.append(
          Sector(
            index: idx,
            itemID: slice.item?.id,
            branchColor: slice.color,
            startAngle: a,
            endAngle: b,
            inner: CGFloat(inside) * unitScale,
            outer: CGFloat(outside) * unitScale,
            path: shape,
            rgb: displayRGB,
            alpha: alpha,
            isTransparentHit: inTail
          )
        )

        if let item = slice.item, isDir {
          parentStates[item.id] = ParentState(
            outer: outer,
            leftInset: left,
            rightInset: right,
            start: slice.start,
            end: slice.end,
            branchMid: d == 0 ? (a + b) / 2 : mid,
            branchHalf: d == 0 ? max(1e-6, (b - a) / 2) : half,
            petal: petal
          )
        }
      }
    }

    self.sectors = builtSectors
    self.smallStrips = builtStrips
    var indexMap: [Int: Sector] = [:]
    var itemMap: [Int: Sector] = [:]
    for sector in builtSectors {
      indexMap[sector.index] = sector
      if let id = sector.itemID { itemMap[id] = sector }
    }
    self.byIndex = indexMap
    self.byItemID = itemMap
  }

  func geometry(for index: Int) -> Sector? { byIndex[index] }
  func geometry(itemID: Int) -> Sector? { byItemID[itemID] }

  func hit(_ point: CGPoint) -> Int? {
    let dx = point.x - center.x
    let dy = point.y - center.y
    let radius = hypot(dx, dy)
    guard radius >= hub else { return nil }
    var angle = atan2(dx, -dy)
    if angle < 0 { angle += 2 * .pi }
    for sector in sectors {
      guard radius >= sector.inner && radius <= sector.outer,
        angle >= sector.startAngle && angle < sector.endAngle
      else { continue }
      if sector.isTransparentHit || sector.path.contains(point, eoFill: true) {
        return sector.index
      }
    }
    return nil
  }

  /// Compatibility entry point used by tests/NativeSmoke.swift.
  func hit(_ point: CGPoint, arcs: [ArcSlice]) -> Int? {
    RingLayout(side: side, arcs: arcs).hit(point)
  }

  private static func arcPath(
    center: CGPoint,
    a: Double,
    b: Double,
    r: Double,
    R: Double,
    left: Double,
    right: Double,
    corner: Double,
    scale: CGFloat
  ) -> Path {
    var path = Path()
    let span = b - a
    if span >= 2 * .pi - 1e-5 {
      let rS = CGFloat(r) * scale
      let RS = CGFloat(R) * scale
      path.addEllipse(in: CGRect(x: center.x - RS, y: center.y - RS, width: RS * 2, height: RS * 2))
      path.addEllipse(in: CGRect(x: center.x - rS, y: center.y - rS, width: rS * 2, height: rS * 2))
      return path
    }

    let cap = span * r * 0.15
    let l = min(left, cap)
    let ri = min(right, cap)
    let radialHalf = max(0, (R - r) * 0.45)
    let round = min(min(corner, cap), radialHalf)

    func pt(_ t: Double, _ v: Double) -> CGPoint {
      CGPoint(
        x: center.x + CGFloat(sin(t) * v) * scale,
        y: center.y - CGFloat(cos(t) * v) * scale
      )
    }
    func start(_ v: Double) -> Double { a + l / v }
    func end(_ v: Double) -> Double { b - ri / v }

    let rS = CGFloat(r) * scale
    let RS = CGFloat(R) * scale
    let halfPi = Double.pi / 2

    if round < 0.05 {
      let ao = start(R), bo = end(R), ai = start(r), bi = end(r)
      guard bo > ao, bi > ai else { return path }
      path.move(to: pt(ai, r))
      path.addLine(to: pt(ao, R))
      path.addArc(
        center: center, radius: RS,
        startAngle: Angle(radians: ao - halfPi), endAngle: Angle(radians: bo - halfPi),
        clockwise: false)
      path.addLine(to: pt(bi, r))
      path.addArc(
        center: center, radius: rS,
        startAngle: Angle(radians: bi - halfPi), endAngle: Angle(radians: ai - halfPi),
        clockwise: true)
      path.closeSubpath()
      return path
    }

    let ao = start(R) + round / R
    let bo = end(R) - round / R
    let ai = start(r) + round / r
    let bi = end(r) - round / r
    guard bo > ao, bi > ai else { return path }

    path.move(to: pt(start(r + round), r + round))
    path.addLine(to: pt(start(R - round), R - round))
    path.addQuadCurve(to: pt(ao, R), control: pt(start(R), R))
    path.addArc(
      center: center, radius: RS,
      startAngle: Angle(radians: ao - halfPi), endAngle: Angle(radians: bo - halfPi),
      clockwise: false)
    path.addQuadCurve(to: pt(end(R - round), R - round), control: pt(end(R), R))
    path.addLine(to: pt(end(r + round), r + round))
    path.addQuadCurve(to: pt(bi, r), control: pt(end(r), r))
    path.addArc(
      center: center, radius: rS,
      startAngle: Angle(radians: bi - halfPi), endAngle: Angle(radians: ai - halfPi),
      clockwise: true)
    path.addQuadCurve(to: pt(start(r + round), r + round), control: pt(start(r), r))
    path.closeSubpath()
    return path
  }
}

@MainActor
func dragToken(_ run: ScanModel, _ item: DiskItem?) -> String {
  guard let item else { return "" }
  return "\(run.id.uuidString)/\(item.id)"
}
