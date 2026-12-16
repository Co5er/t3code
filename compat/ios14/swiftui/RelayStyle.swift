import SwiftUI
import UIKit

private struct LegacyMaterial: UIViewRepresentable {
  let style: UIBlurEffect.Style

  func makeUIView(context: Context) -> UIVisualEffectView {
    UIVisualEffectView(effect: UIBlurEffect(style: style))
  }

  func updateUIView(_ view: UIVisualEffectView, context: Context) {
    if context.coordinator.style != style {
      context.coordinator.style = style
      view.effect = UIBlurEffect(style: style)
    }
  }

  final class Coordinator { var style: UIBlurEffect.Style? }
  func makeCoordinator() -> Coordinator { Coordinator() }
}

extension ShapeStyleValue {
  var legacyColor: Color {
    if let color { return color }
    if let first = colors?.first { return first }
    switch hierarchical {
    case .secondary: return .secondary
    case .tertiary: return Color(UIColor.tertiaryLabel)
    case .quaternary: return Color(UIColor.quaternaryLabel)
    case .quinary: return Color(UIColor.quaternaryLabel).opacity(0.6)
    default: return .primary
    }
  }

  private var blur: UIBlurEffect.Style {
    switch material {
    case .ultraThin: return .systemUltraThinMaterial
    case .thin: return .systemThinMaterial
    case .thick: return .systemThickMaterial
    case .ultraThick: return .systemChromeMaterial
    case .bar: return .systemChromeMaterial
    default: return .systemMaterial
    }
  }

  @ViewBuilder var legacyFill: some View {
    let gradient = Gradient(colors: colors?.isEmpty == false ? (colors ?? []) : [legacyColor])
    switch type {
    case .color, .hierarchical:
      legacyColor
    case .material:
      LegacyMaterial(style: blur).allowsHitTesting(false)
    case .linearGradient:
      LinearGradient(gradient: gradient, startPoint: startPoint ?? .leading, endPoint: endPoint ?? .trailing)
    case .radialGradient:
      RadialGradient(gradient: gradient, center: center ?? .center,
                     startRadius: startRadius ?? 0, endRadius: endRadius ?? 100)
    case .angularGradient:
      AngularGradient(gradient: gradient, center: center ?? .center)
    }
  }
}

extension BackgroundModifier {
  @ViewBuilder func legacyBackground(_ style: ShapeStyleValue) -> some View {
    switch shape {
    case .capsule: style.legacyFill.clipShape(makeCapsule(style: roundedCornerStyle))
    case .circle: style.legacyFill.clipShape(Circle())
    case .containerRelativeShape: style.legacyFill.clipShape(ContainerRelativeShape())
    case .ellipse: style.legacyFill.clipShape(Ellipse())
    case .rectangle: style.legacyFill
    case .roundedRectangle:
      style.legacyFill.clipShape(makeRoundedRectangle(cornerRadius: cornerRadius, cornerSize: cornerSize, style: roundedCornerStyle))
    case nil: style.legacyFill.ignoresSafeArea(edges: ignoresSafeAreaEdges.toEdge())
    }
  }
}

extension View {
  @ViewBuilder func relayContainer<S: InsettableShape>(_ shape: S) -> some View {
    if #available(iOS 15, *) {
      containerShape(shape)
    } else {
      contentShape(shape)
    }
  }

  @ViewBuilder func relayTint(_ color: Color) -> some View {
    if #available(iOS 16, *) { tint(color) } else { accentColor(color) }
  }

  @ViewBuilder func relayBordered(prominent: Bool) -> some View {
    if #available(iOS 15, *) {
      if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    } else {
      buttonStyle(LegacyBorderedButton(prominent: prominent))
    }
  }
}

struct LegacyBorderKey: EnvironmentKey {
  static let defaultValue: CGFloat = 8
}

extension EnvironmentValues {
  var relayButtonRadius: CGFloat {
    get { self[LegacyBorderKey.self] }
    set { self[LegacyBorderKey.self] = newValue }
  }
}

struct LegacyBorderedButton: SwiftUI.ButtonStyle {
  let prominent: Bool
  @Environment(\.relayButtonRadius) private var radius
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.padding(.vertical, 7).padding(.horizontal, 12)
      .foregroundColor(prominent ? .white : .accentColor)
      .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
        .fill(Color.accentColor.opacity(prominent ? 1 : 0.14)))
      .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
  }
}

struct LegacyToggleButton: SwiftUI.ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    SwiftUI.Button(action: { configuration.isOn.toggle() }) { configuration.label }
      .buttonStyle(LegacyBorderedButton(prominent: configuration.isOn))
      .accessibility(addTraits: configuration.isOn ? .isSelected : [])
  }
}

extension DynamicTypeSizeModifier {
  // ContentSizeCategory covers the same twelve user-selectable sizes.
  func clamped(_ current: ContentSizeCategory) -> ContentSizeCategory {
    let categories: [ContentSizeCategory] = [
      .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
      .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
      .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge
    ]
    let sizes: [DynamicTypeSizeType] = [
      .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge, .accessibility1,
      .accessibility2, .accessibility3, .accessibility4, .accessibility5
    ]
    let value = categories.firstIndex(of: current) ?? 3
    let lower = min.flatMap { sizes.firstIndex(of: $0) } ?? 0
    let upper = max.flatMap { sizes.firstIndex(of: $0) } ?? (sizes.count - 1)
    return categories[size.flatMap { sizes.firstIndex(of: $0) } ?? Swift.min(upper, Swift.max(lower, value))]
  }
}
