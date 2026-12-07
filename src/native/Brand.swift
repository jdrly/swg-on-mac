// Visual tokens and shared components for SWG on Mac, matching docs/design/swgonmac.pen
// (dark and light themes, Increase Contrast support) and the brand typography (Unbounded
// for the wordmark, JetBrains Mono for HUD labels, badges and primary actions; bundled in
// Resources/Fonts under SIL OFL 1.1). System Settings panes stay native macOS controls.

import AppKit
import SwiftUI

enum Brand {
  // MARK: Colours (dark, light; Increase Contrast raises hairline borders)

  static let bg = dynamic(0x05060A, 0xF3F1EC)
  static let bgRaised = dynamic(0x0B0D14, 0xFFFFFF)
  static let surface = dynamic(0x10131C, 0xE9E6DF)
  static let surfaceHover = dynamic(0x151926, 0xDFDBD2)
  static let border = dynamic(0x1D2230, 0xD3CFC5, contrast: (0x3A435A, 0x9C978B))
  static let borderStrong = dynamic(0x2C3345, 0xB5B0A4, contrast: (0x4A5470, 0x8C877C))
  static let fg = dynamic(0xEEF1F6, 0x0B0D14)
  static let fg2 = dynamic(0x9AA3B5, 0x4A4F5C)
  static let fg3 = dynamic(0x7B8496, 0x62676F)
  static let accent = dynamic(0x2FD5FF, 0x0A8DB8)
  static let accentSoft = dynamic(0x2FD5FF, 0x0A8DB8, alpha: (0.10, 0.08))
  static let accentBorder = dynamic(0x2FD5FF, 0x0A8DB8, alpha: (0.30, 0.30))
  static let onAccent = dynamic(0x05060A, 0xFFFFFF)
  static let good = dynamic(0x30D158, 0x248A3D)
  static let warning = dynamic(0xFFB020, 0x9A5900, contrast: (0xFFC24D, 0x8A4F00))
  static let warningSoft = dynamic(0xFFB020, 0xB86E00, alpha: (0.10, 0.08))
  static let bad = Color(nsColor: .systemRed)

  // Raw RGB colours for Core Graphics Canvas (OrbitalBackground)
  static func ink(dark: Bool) -> Color { dark ? Color(hex: 0xEEF1F6) : Color(hex: 0x0B0D14) }
  static func cyan(dark: Bool) -> Color { dark ? Color(hex: 0x2FD5FF) : Color(hex: 0x0A8DB8) }
  static func ring(dark: Bool) -> Color { dark ? Color(hex: 0x2C3345) : Color(hex: 0xB5B0A4) }

  private static func dynamic(
    _ dark: UInt32,
    _ light: UInt32,
    alpha: (Double, Double) = (1, 1),
    contrast: (UInt32, UInt32)? = nil
  ) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let match = appearance.bestMatch(from: [
        .darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
      ])
      let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
      let high = match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
      let hex = high && contrast != nil ? (isDark ? contrast!.0 : contrast!.1) : (isDark ? dark : light)
      return NSColor(hex: hex, alpha: isDark ? alpha.0 : alpha.1)
    })
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: Double = 1) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
      green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255,
      alpha: alpha
    )
  }
}

extension Color {
  init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

// MARK: - Typography

extension Font {
  // Unbounded: wordmark only
  static func display(
    _ size: CGFloat,
    _ weight: Font.Weight = .heavy,
    relativeTo style: Font.TextStyle = .largeTitle
  ) -> Font {
    .custom("Unbounded", size: size, relativeTo: style).weight(weight)
  }

  // JetBrains Mono: section labels, badges, file paths, primary action
  static func mono(
    _ size: CGFloat,
    _ weight: Font.Weight = .semibold,
    relativeTo style: Font.TextStyle = .caption
  ) -> Font {
    .custom("JetBrains Mono", size: size, relativeTo: style).weight(weight)
  }
}

// MARK: - Shared UI components

struct SectionLabel<Trailing: View>: View {
  let title: String
  @ViewBuilder var trailing: Trailing

  var body: some View {
    HStack(alignment: .center) {
      Text("// " + title)
        .font(.mono(10.5))
        .tracking(1.8)
        .textCase(.uppercase)
        .foregroundStyle(Brand.fg2)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 8)
      trailing
    }
  }
}

extension SectionLabel where Trailing == EmptyView {
  init(_ title: String) { self.init(title: title) { EmptyView() } }
}

struct HUDNote: View {
  let text: String
  var color: Color = Brand.fg3

  var body: some View {
    Text(text)
      .font(.mono(10, .medium))
      .tracking(1.5)
      .textCase(.uppercase)
      .foregroundStyle(color)
      .lineLimit(1)
  }
}

struct StatusPip: View {
  let color: Color
  var size: CGFloat = 6

  var body: some View {
    Rectangle()
      .fill(color)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

struct Chip: View {
  let text: String
  var symbol: String?
  var pip: Color?
  var tint: Color = Brand.fg2
  var fill: Color = Brand.bgRaised
  var stroke: Color = Brand.borderStrong
  var uppercase: Bool = true
  var tracking: CGFloat = 1.4

  var body: some View {
    HStack(spacing: 7) {
      if let pip { StatusPip(color: pip) }
      if let symbol {
        Image(systemName: symbol)
          .font(.system(size: 10, weight: .semibold))
      }
      Text(uppercase ? text.uppercased() : text)
        .font(.mono(10, .semibold))
        .tracking(tracking)
        .lineLimit(1)
    }
    .foregroundStyle(tint)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(fill, in: .rect(cornerRadius: 4))
    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 1))
    .fixedSize()
  }
}

struct DriverBadge: View {
  let driver: GraphicsDriver
  let selected: Bool

  var body: some View {
    Text(driver.badgeLabel)
      .font(.mono(10, .semibold))
      .tracking(0.4)
      .foregroundStyle(selected ? Brand.accent : Brand.fg3)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(selected ? Brand.bgRaised : Brand.surface, in: .rect(cornerRadius: 4))
      .overlay(
        RoundedRectangle(cornerRadius: 4)
          .strokeBorder(selected ? Brand.accentBorder : Brand.border, lineWidth: 1)
      )
      .lineLimit(1)
      .fixedSize()
  }
}

extension View {
  func brandPanel(cornerRadius: CGFloat = 8, padding: CGFloat = 0) -> some View {
    self
      .padding(padding)
      .background(Brand.bgRaised, in: .rect(cornerRadius: cornerRadius))
      .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Brand.border, lineWidth: 1))
  }
}

struct BrandPrimaryButtonStyle: ButtonStyle {
  var minHeight: CGFloat = 52
  var fontSize: CGFloat = 15
  var letterSpacing: CGFloat = 2

  func makeBody(configuration: Configuration) -> some View {
    Face(
      configuration: configuration,
      minHeight: minHeight,
      fontSize: fontSize,
      letterSpacing: letterSpacing
    )
  }

  private struct Face: View {
    let configuration: ButtonStyleConfiguration
    let minHeight: CGFloat
    let fontSize: CGFloat
    let letterSpacing: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
      configuration.label
        .font(.mono(fontSize, .bold, relativeTo: .title3))
        .tracking(letterSpacing)
        .textCase(.uppercase)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .foregroundStyle(isEnabled ? Brand.onAccent : Brand.fg3)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .padding(.horizontal, 16)
        .background(
          isEnabled ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Brand.surface),
          in: .rect(cornerRadius: 6)
        )
        .overlay {
          if !isEnabled {
            RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.borderStrong, lineWidth: 1)
          }
        }
        .brightness(isEnabled ? (configuration.isPressed ? -0.08 : hovered ? 0.06 : 0) : 0)
        .scaleEffect(configuration.isPressed ? 0.99 : 1)
        .animation(.snappy(duration: 0.14), value: configuration.isPressed)
        .onHover { hovered = $0 }
        .contentShape(.rect(cornerRadius: 6))
    }
  }
}

struct BrandSecondaryButtonStyle: ButtonStyle {
  var minHeight: CGFloat = 40

  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, minHeight: minHeight)
  }

  private struct Face: View {
    let configuration: ButtonStyleConfiguration
    let minHeight: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(isEnabled ? Brand.fg : Brand.fg3)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .padding(.horizontal, 14)
        .background(hovered && isEnabled ? Brand.surfaceHover : Brand.bgRaised, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.borderStrong, lineWidth: 1))
        .opacity(configuration.isPressed ? 0.85 : 1)
        .onHover { hovered = $0 }
        .contentShape(.rect(cornerRadius: 6))
    }
  }
}

// "SWG" heavy, cyan rule + "ON MAC" light and tracked, matching docs/design/swgonmac.pen.
struct Wordmark: View {
  var size: CGFloat = 52

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("SWG")
        .font(.display(size, .heavy))
        .tracking(-size * 0.038)
        .foregroundStyle(Brand.fg)
      HStack(spacing: size * 0.19) {
        Rectangle()
          .fill(Brand.accent)
          .frame(width: size * 0.65, height: max(2, size * 0.048))
        Text("ON MAC")
          .font(.display(size * 0.327, .light, relativeTo: .title2))
          .tracking(size * 0.115)
          .foregroundStyle(Brand.accent)
      }
      .padding(.leading, 3)
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("SWG on Mac")
    .accessibilityAddTraits(.isHeader)
  }
}

// Static orbital backdrop from docs/design/swgonmac.pen (zero per-frame animation cost).
struct OrbitalBackground: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    ZStack {
      Brand.bg
      Canvas { g, size in
        let cyan = Brand.cyan(dark: dark)
        let ink = Brand.ink(dark: dark)
        let ring = Brand.ring(dark: dark)
        let center = CGPoint(x: max(size.width * 0.62, size.width - 269), y: 110)

        // Orbital cyan radial glow
        let glowRect = CGRect(x: center.x - 320, y: center.y - 250, width: 640, height: 420)
        g.fill(
          Path(ellipseIn: glowRect),
          with: .radialGradient(
            Gradient(colors: [cyan.opacity(dark ? 0.095 : 0.07), cyan.opacity(0)]),
            center: CGPoint(x: glowRect.midX, y: glowRect.midY),
            startRadius: 0,
            endRadius: 320
          )
        )

        // Concentric orbital rings (140, 240, 350, 480)
        var rings = Path()
        for radius in [140.0, 240.0, 350.0, 480.0] {
          rings.addEllipse(in: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
          ))
        }
        g.stroke(rings, with: .color(ring.opacity(0.33)), lineWidth: 1)

        // Five star streaks positioned relative to the orbital center
        let streaks: [(dx: CGFloat, dy: CGFloat, w: CGFloat, h: CGFloat, deg: CGFloat, accent: Bool, aDark: Double, aLight: Double)] = [
          (-281, -72, 64, 1.5, 14, false, 0.40, 0.27),
          (-166, -18, 48, 1.5, 12, true, 0.53, 0.40),
          (84, 58, 52, 1.5, -16, false, 0.33, 0.20),
          (-366, 8, 38, 1.0, 6, true, 0.40, 0.27),
          (-31, -62, 30, 1.0, 24, false, 0.27, 0.16),
        ]
        for s in streaks {
          var ctx = g
          ctx.translateBy(x: center.x + s.dx, y: center.y + s.dy)
          ctx.rotate(by: .degrees(s.deg))
          let color = (s.accent ? cyan : ink).opacity(dark ? s.aDark : s.aLight)
          ctx.fill(
            Path(roundedRect: CGRect(x: 0, y: 0, width: s.w, height: s.h), cornerRadius: 1),
            with: .color(color)
          )
        }
      }
    }
    .ignoresSafeArea()
    .accessibilityHidden(true)
  }
}
