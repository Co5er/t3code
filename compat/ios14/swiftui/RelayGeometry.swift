import SwiftUI

// GeometryReader as a background receives the final size without imposing a
// greedy proposal. The action also runs once on insertion, like SwiftUI 4.
extension View {
  @ViewBuilder
  func relayGeometry<Value: Equatable & Sendable>(
    for type: Value.Type, of transform: @escaping @Sendable (GeometryProxy) -> Value,
    action: @escaping (Value) -> Void
  ) -> some View {
    if #available(iOS 16, *) {
      onGeometryChange(for: type, of: transform, action: action)
    } else {
      background(GeometryReader { proxy in
        let value = transform(proxy)
        Color.clear.onAppear { action(value) }.onChange(of: value, perform: action)
      })
    }
  }

  @ViewBuilder
  func relayDimensions(_ dimensions: UniversalLayoutDimensions) -> some View {
    if #available(iOS 16, *) {
      layoutValue(key: UniversalLayoutDimensionsKey.self, value: dimensions)
    } else {
      self
    }
  }

  @ViewBuilder
  func relayPercentageParent(scrollAxes: Axis.Set = []) -> some View {
    if #available(iOS 16, *) {
      self
    } else {
      modifier(LegacyParentSize(scrollAxes: scrollAxes))
    }
  }
}

private struct LegacyParentSizeKey: EnvironmentKey {
  static let defaultValue = CGSize.zero
}

extension EnvironmentValues {
  fileprivate var legacyParentSize: CGSize {
    get { self[LegacyParentSizeKey.self] }
    set { self[LegacyParentSizeKey.self] = newValue }
  }
}

private struct LegacyParentSize: ViewModifier {
  let scrollAxes: Axis.Set
  @State private var size: CGSize = .zero

  func body(content: Content) -> some View {
    content.environment(\.legacyParentSize, size)
      .relayGeometry(for: CGSize.self, of: { $0.size }) { measured in
        let next = CGSize(
          width: scrollAxes.contains(.horizontal) ? 0 : measured.width,
          height: scrollAxes.contains(.vertical) ? 0 : measured.height
        )
        if size != next { size = next }
      }
  }
}

struct LegacyPercentageFrame: ViewModifier {
  let dimensions: UniversalLayoutDimensions
  @Environment(\.legacyParentSize) private var parent

  static func length(_ fraction: CGFloat?, of base: CGFloat) -> CGFloat? {
    guard base > 0, let fraction, fraction >= 0, (fraction * base).isFinite else { return nil }
    return fraction * base
  }

  func body(content: Content) -> some View {
    content.frame(width: Self.length(dimensions.widthFraction, of: parent.width),
                  height: Self.length(dimensions.heightFraction, of: parent.height))
  }
}
