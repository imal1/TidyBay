import AppKit
import SwiftUI

enum GlassMaterial: String, CaseIterable, Identifiable {
  case standard, clear, solid
  var id: String { rawValue }
  var title: String {
    switch self {
    case .standard: return "标准玻璃"
    case .clear: return "透亮玻璃"
    case .solid: return "降低透明度"
    }
  }
  func effective(reduceTransparency: Bool) -> GlassMaterial {
    reduceTransparency && self != .clear ? .solid : self
  }
}

private struct GlassMaterialKey: EnvironmentKey {
  static let defaultValue: GlassMaterial = .standard
}

extension EnvironmentValues {
  var glassMaterial: GlassMaterial {
    get { self[GlassMaterialKey.self] }
    set { self[GlassMaterialKey.self] = newValue }
  }
}

extension Color {
  init(hex: UInt32, opacity: Double = 1) {
    self.init(
      .sRGB,
      red: Double((hex >> 16) & 0xff) / 255,
      green: Double((hex >> 8) & 0xff) / 255,
      blue: Double(hex & 0xff) / 255,
      opacity: opacity
    )
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
      green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255,
      alpha: alpha
    )
  }
}

/// Visual tokens matching Gitaa's liquid glass transparency and docs/design/index.html.
struct GlassPalette {
  let dark: Bool
  let material: GlassMaterial

  init(scheme: ColorScheme, material: GlassMaterial, reduceTransparency: Bool = false) {
    self.dark = scheme == .dark
    self.material = material.effective(reduceTransparency: reduceTransparency)
  }

  var paperHex: UInt32 { dark ? 0x1c2027 : 0xffffff }
  var barHex: UInt32 { dark ? 0x242932 : 0xf6f8fb }

  // Gitaa art.rs:142 — reading surface opacity over the shared glass backdrop.
  var contentOpacity: Double {
    switch material {
    case .standard: return 0.44
    case .clear: return 0.34
    case .solid: return 1.0
    }
  }

  // Gitaa art.rs:133 — sidebar tint over the shared glass backdrop.
  var sidebarTint: Color {
    if material == .solid { return Color(hex: barHex) }
    return dark ? Color(hex: 0x1c2634, opacity: 0.24) : Color(hex: 0xf4f9ff, opacity: 0.33)
  }

  // Gitaa layout.rs:143 — content area tint over the shared glass backdrop.
  var contentTint: Color {
    Color(hex: paperHex, opacity: contentOpacity)
  }

  // Gitaa art.rs:126 — top/bottom chrome tint.
  var chromeTint: Color {
    if material == .solid { return Color(hex: barHex) }
    return dark ? Color(hex: 0x263245, opacity: 0.30) : Color(hex: 0xffffff, opacity: 0.28)
  }

  // Subtle card surface for grouped rows (docs/design/index.html .group).
  var tileFill: Color {
    if material == .solid { return Color(hex: dark ? 0x292e39 : 0xffffff) }
    return dark ? Color(hex: 0x3a3e47, opacity: 0.42) : Color(hex: 0xffffff, opacity: 0.54)
  }

  var glassControlFill: Color {
    if material == .solid { return Color(hex: dark ? 0x292e39 : 0xffffff) }
    return dark ? Color(hex: 0x576373, opacity: 0.34) : Color(hex: 0xffffff, opacity: 0.60)
  }

  var trackFill: Color {
    dark ? Color(hex: 0xa2b9d3, opacity: 0.15) : Color(hex: 0x283d5a, opacity: 0.075)
  }

  var line: Color {
    dark ? Color(hex: 0xe6f0ff, opacity: 0.14) : Color(hex: 0x2c405c, opacity: 0.125)
  }

  var hair: Color {
    dark ? Color(hex: 0xe6f0ff, opacity: 0.085) : Color(hex: 0x283a55, opacity: 0.075)
  }

  var shine: Color {
    dark ? Color(hex: 0xffffff, opacity: 0.22) : Color(hex: 0xffffff, opacity: 0.90)
  }

  var edge: Color {
    dark ? Color(hex: 0xe6f2ff, opacity: 0.11) : Color(hex: 0xffffff, opacity: 0.72)
  }

  var stroke: Color {
    dark ? Color(hex: 0xffffff, opacity: 0.105) : Color(hex: 0x425679, opacity: 0.14)
  }

  var hoverFill: Color {
    dark ? Color(hex: 0xe2eeff, opacity: 0.055) : Color(hex: 0x1c324c, opacity: 0.04)
  }

  var selectedFill: Color {
    dark ? Color(hex: 0xe2eeff, opacity: 0.105) : Color(hex: 0x1c324c, opacity: 0.078)
  }

  var navSelection: Color {
    dark ? Color(hex: 0xe2eeff, opacity: 0.115) : Color(hex: 0x1c324c, opacity: 0.085)
  }

  var quietText: Color {
    dark ? Color(hex: 0xc2d4ee) : Color(hex: 0x526276)
  }

  var subtitleText: Color {
    dark ? Color(hex: 0xdce6f6) : Color(hex: 0x414d60)
  }

  // Semantic icon colors from docs/design/index.html.
  var iconBlue: Color { dark ? Color(hex: 0x61afff) : Color(hex: 0x0066cc) }
  var iconSea: Color { dark ? Color(hex: 0x4ad2db) : Color(hex: 0x007f93) }
  var iconMint: Color { dark ? Color(hex: 0x4ad796) : Color(hex: 0x068058) }
  var iconIris: Color { dark ? Color(hex: 0xb3a1ff) : Color(hex: 0x6753cf) }
  var iconOrange: Color { dark ? Color(hex: 0xffac55) : Color(hex: 0xbd560c) }
  var iconRose: Color { dark ? Color(hex: 0xff809f) : Color(hex: 0xc33d62) }

  func iconColor(for destination: Destination) -> Color {
    switch destination {
    case .overview, .disks: return iconBlue
    case .uninstall: return iconIris
    case .caches: return iconOrange
    case .visibility: return iconSea
    case .tool(let kind): return iconColor(for: kind)
    }
  }

  func iconColor(for kind: ToolKind) -> Color {
    switch kind {
    case .developer: return iconOrange
    case .ai, .permissions: return iconIris
    case .duplicates: return iconBlue
    case .messenger, .startup: return iconMint
    case .leftovers: return iconRose
    case .downloads, .browser: return iconSea
    }
  }

  // Gitaa art.rs:254 — contrast wash inside NSGlassEffectView.contentView.
  var backdropContrastNSColor: NSColor {
    dark ? NSColor(hex: 0x000000, alpha: 0.55) : NSColor(hex: 0xffffff, alpha: 0.42)
  }

  var solidBarNSColor: NSColor { NSColor(hex: barHex, alpha: 1.0) }
}

/// Root liquid glass backdrop mirroring Gitaa's glass_backdrop + apply_window_material.
struct GlassWindowBackdrop: NSViewRepresentable {
  let dark: Bool
  let material: GlassMaterial

  func makeNSView(context: Context) -> BackdropHostView {
    let view = BackdropHostView()
    view.configure(dark: dark, material: material)
    return view
  }

  func updateNSView(_ nsView: BackdropHostView, context: Context) {
    nsView.configure(dark: dark, material: material)
  }
}

final class BackdropHostView: NSView {
  private var currentDark = false
  private var currentMaterial: GlassMaterial = .standard
  private var backdropView: NSView?
  private var installedKind: Int = -1

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    autoresizingMask = [.width, .height]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyWindowChrome()
  }

  func configure(dark: Bool, material: GlassMaterial) {
    currentDark = dark
    currentMaterial = material
    applyWindowChrome()
    rebuildIfNeeded()
    updateColors()
  }

  private func applyWindowChrome() {
    guard let window else { return }
    if !window.styleMask.contains(.fullSizeContentView) {
      window.styleMask.insert(.fullSizeContentView)
    }
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.toolbar = nil
    let palette = GlassPalette(scheme: currentDark ? .dark : .light, material: currentMaterial)
    if currentMaterial == .solid {
      window.isOpaque = true
      window.backgroundColor = palette.solidBarNSColor
    } else {
      window.isOpaque = false
      window.backgroundColor = .clear
    }
  }

  private func targetKind() -> Int {
    if currentMaterial == .solid { return 0 }
    if #available(macOS 26.0, *) { return 1 }
    return 2
  }

  private func rebuildIfNeeded() {
    let kind = targetKind()
    if kind == installedKind, backdropView != nil { return }
    backdropView?.removeFromSuperview()
    installedKind = kind
    let view: NSView
    if kind == 0 {
      let solid = SolidFillView(frame: bounds)
      solid.autoresizingMask = [.width, .height]
      view = solid
    } else if kind == 1, #available(macOS 26.0, *) {
      let glass = NSGlassEffectView(frame: bounds)
      glass.autoresizingMask = [.width, .height]
      let contrast = SolidFillView(frame: bounds)
      contrast.autoresizingMask = [.width, .height]
      glass.contentView = contrast
      view = glass
    } else {
      let effect = NSVisualEffectView(frame: bounds)
      effect.autoresizingMask = [.width, .height]
      effect.blendingMode = .behindWindow
      effect.state = .active
      view = effect
    }
    addSubview(view)
    backdropView = view
  }

  private func updateColors() {
    let palette = GlassPalette(scheme: currentDark ? .dark : .light, material: currentMaterial)
    if let solid = backdropView as? SolidFillView {
      solid.fillColor = palette.solidBarNSColor
    } else if #available(macOS 26.0, *), let glass = backdropView as? NSGlassEffectView {
      glass.style = currentMaterial == .clear ? .clear : .regular
      if let contrast = glass.contentView as? SolidFillView {
        contrast.fillColor = palette.backdropContrastNSColor
      }
    } else if let effect = backdropView as? NSVisualEffectView {
      effect.material = currentMaterial == .clear ? .hudWindow : .sidebar
    }
  }
}

private final class SolidFillView: NSView {
  var fillColor: NSColor = .clear {
    didSet { needsDisplay = true }
  }
  override var isOpaque: Bool { fillColor.alphaComponent >= 1 }
  override func draw(_ dirtyRect: NSRect) {
    fillColor.setFill()
    dirtyRect.fill()
  }
}

/// Native window drag & double-click zoom region for the custom unified titlebar.
struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> DragRegionView { DragRegionView() }
  func updateNSView(_ nsView: DragRegionView, context: Context) {}
}

final class DragRegionView: NSView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseUp(with event: NSEvent) {
    if event.clickCount == 2 {
      window?.performZoom(nil)
    } else {
      super.mouseUp(with: event)
    }
  }
}

struct GlassPillStyle: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    content
      .background(palette.glassControlFill, in: Capsule())
      .overlay(
        Capsule().strokeBorder(palette.stroke, lineWidth: 0.75)
      )
      .shadow(
        color: Color.black.opacity(palette.dark ? 0.22 : 0.08),
        radius: 3, y: 1
      )
  }
}

struct GlassCardModifier: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let radius: CGFloat

  func body(content: Content) -> some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    content
      .background(palette.tileFill, in: RoundedRectangle(cornerRadius: radius))
      .overlay(
        RoundedRectangle(cornerRadius: radius).strokeBorder(palette.hair, lineWidth: 1)
      )
  }
}

extension View {
  func glassPill() -> some View { modifier(GlassPillStyle()) }
  func glassCard(radius: CGFloat = 14) -> some View { modifier(GlassCardModifier(radius: radius)) }
}

struct GlassSearchField: View {
  let placeholder: String
  @Binding var text: String
  @Environment(\.colorScheme) private var scheme
  @Environment(\.glassMaterial) private var material
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let palette = GlassPalette(
      scheme: scheme, material: material, reduceTransparency: reduceTransparency)
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
      TextField(placeholder, text: $text)
        .textFieldStyle(.plain)
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("清除搜索")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(palette.trackFill, in: Capsule())
    .overlay(Capsule().strokeBorder(palette.hair, lineWidth: 0.75))
  }
}
