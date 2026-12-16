import SwiftUI
import UIKit

struct RelayPrivacy: ViewModifier {
  let sensitive: Bool
  @Environment(\.scenePhase) private var phase
  @State private var captured = UIScreen.main.isCaptured

  func body(content: Content) -> some View {
    let obscured = sensitive && (captured || phase != .active)
    content.redacted(reason: obscured ? .placeholder : [])
      .accessibility(hidden: obscured)
      .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
        captured = UIScreen.main.isCaptured
      }
  }
}

struct RelaySeparators: ViewModifier {
  var edges: VerticalEdgeOptions
  var color: Color?
  var visible: Bool
  @ViewBuilder func body(content: Content) -> some View {
    content.overlay(VStack(spacing: 0) {
      if edges != .bottom { line }
      Spacer(minLength: 0)
      if edges != .top { line }
    }.allowsHitTesting(false))
  }

  private var line: some View {
    (visible ? (color ?? Color(UIColor.separator)) : Color(UIColor.systemBackground))
      .frame(height: 1 / UIScreen.main.scale)
  }
}

struct RelayIndicators {
  let axes: Axis.Set
  let visible: Bool
  func value(for requested: Axis.Set) -> Bool? {
    axes.isDisjoint(with: requested) ? nil : visible
  }
}
private struct IndicatorKey: EnvironmentKey {
  static let defaultValue: RelayIndicators? = nil
}
private struct MenuOrderKey: EnvironmentKey {
  static let defaultValue: MenuOrderType = .automatic
}

extension EnvironmentValues {
  var relayIndicators: RelayIndicators? {
    get { self[IndicatorKey.self] }
    set { self[IndicatorKey.self] = newValue }
  }
  var legacyMenuOrder: MenuOrderType {
    get { self[MenuOrderKey.self] }
    set { self[MenuOrderKey.self] = newValue }
  }
}

// Keep the original actions as SwiftUI children. A 14.x Alert can only host
// two native buttons and cannot host editable fields.
private struct LegacyDialogDismiss: EnvironmentKey {
  static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
  var relayDismiss: (() -> Void)? {
    get { self[LegacyDialogDismiss.self] }
    set { self[LegacyDialogDismiss.self] = newValue }
  }
}

extension View {
  func relayDialog<M: View, A: View>(
    _ title: String, visible: Binding<Bool>, message: M, actions: A
  ) -> some View {
    sheet(isPresented: visible) {
      VStack(spacing: 16) {
        if !title.isEmpty { Text(title).font(.headline) }
        message
        Divider()
        ScrollView { VStack(spacing: 14) { actions } }
        SwiftUI.Button(action: { visible.wrappedValue = false }) {
          Image(systemName: "xmark.circle.fill").font(.title2)
        }
        .accessibility(label: Text(NSLocalizedString("Close", comment: "Dismiss dialog")))
      }
      .padding()
      .environment(\.relayDismiss, { visible.wrappedValue = false })
    }
  }

  @ViewBuilder func relayRefresh(_ perform: @escaping () async -> Void) -> some View {
    if #available(iOS 15, *) {
      refreshable { await perform() }
    } else {
      modifier(LegacyRefresh(perform: perform))
    }
  }
}

private struct LegacyRefresh: ViewModifier {
  let perform: () async -> Void
  @State private var busy = false

  private func refresh() {
    guard !busy else { return }
    busy = true
    Task { @MainActor in
      await perform()
      busy = false
    }
  }

  func body(content: Content) -> some View {
    content.simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { gesture in
      if gesture.startLocation.y < 70 && gesture.translation.height > 80 &&
          gesture.translation.height > abs(gesture.translation.width) {
        refresh()
      }
    })
    .overlay(Group { if busy { SwiftUI.ProgressView().padding(6) } }, alignment: .top)
    .accessibilityAction(named: Text(NSLocalizedString("Refresh", comment: "Pull to refresh"))) { refresh() }
  }
}

struct RelaySwipe: View {
  let row: AnyView
  let leading: SlotView?
  let trailing: SlotView?
  let leadingFull: Bool
  let trailingFull: Bool
  @Environment(\.layoutDirection) private var direction
  @State private var offset: CGFloat = 0
  @State private var width: CGFloat = 0
  @GestureState private var drag: CGFloat = 0

  private var sign: CGFloat { direction == .rightToLeft ? -1 : 1 }
  private var reveal: CGFloat { min(150, max(64, width * 0.4)) }
  private var shift: CGFloat {
    let proposed = offset + drag * sign
    return min(leading == nil ? 0 : width, max(trailing == nil ? 0 : -width, proposed))
  }

  private func finish(_ value: DragGesture.Value) {
    let end = offset + value.translation.width * sign
    guard abs(value.translation.width) > abs(value.translation.height) else { return }
    let slot = end > 0 ? leading : trailing
    let full = end > 0 ? leadingFull : trailingFull
    if full, width > 0, abs(end) > width * 0.7,
       let first = slot?.props.children?.first?.childView as? Button {
      first.props.onButtonPress()
      offset = 0
    } else {
      offset = slot != nil && abs(end) > reveal / 3 ? (end > 0 ? reveal : -reveal) : 0
    }
  }

  var body: some View {
    row.offset(x: sign * shift)
      .overlay(HStack(spacing: 0) {
        if shift > 0 { leading.frame(width: shift).clipped() }
        Spacer(minLength: 0)
        if shift < 0 { trailing.frame(width: -shift).clipped() }
      })
      .clipped()
      .relayGeometry(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
      .simultaneousGesture(DragGesture(minimumDistance: 16)
        .updating($drag) { value, current, _ in
          if abs(value.translation.width) > abs(value.translation.height) { current = value.translation.width }
        }.onEnded { value in withAnimation { finish(value) } })
      .environment(\.relayDismiss, { withAnimation { offset = 0 } })
  }
}

// Change only the closest presenting controller. Restore its previous state
// when the SwiftUI modifier goes away.
struct RelayDismissPolicy: UIViewControllerRepresentable {
  let disabled: Bool
  final class Controller: UIViewController {
    weak var owner: UIViewController?
    var previous = false
    var disabled = false
    func apply() {
      guard var host = parent else { return }
      while let next = host.parent { host = next }
      guard host.presentingViewController != nil else { return }
      if owner !== host {
        restore()
        owner = host
        previous = host.isModalInPresentation
      }
      host.isModalInPresentation = disabled
    }
    func restore() {
      owner?.isModalInPresentation = previous
      owner = nil
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      apply()
    }
  }
  func makeUIViewController(context: Context) -> Controller { Controller() }
  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.disabled = disabled
    controller.apply()
  }
  static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }
}
