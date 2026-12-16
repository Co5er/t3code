import SwiftUI
import UIKit

// Provide only the data consumed by the adapters. The device build checks
// the actual bridge types. This executable always renders the legacy views,
// even when the simulator has Swift Charts, FocusState and text selection.
enum SubmitLabelType {
  case continueLabel, done, go, join, next, `return`, route, search, send
}
struct ChartDataPoint {
  let xValue: String
  let y: Double
  let color: Color?
}
struct BarChartStyle {
  var width: Double?
  var cornerRadius: Double = 2
}
final class ChartProps: ObservableObject {
  let animate = false
  let barStyle: BarChartStyle? = BarChartStyle()
  let data = [
    ChartDataPoint(xValue: "1", y: 2, color: .red),
    ChartDataPoint(xValue: "2", y: 0, color: .black),
    ChartDataPoint(xValue: "1", y: 1, color: .blue),
    ChartDataPoint(xValue: "3", y: 1, color: .green)
  ]
}

private final class FormState: ObservableObject {
  @Published var text = "中文"
  @Published var selection: [String: Int]?
  @Published var focused = false
  var edits: [String] = []
  var submissions = 0
}

private struct FormView: View {
  @ObservedObject var state: FormState
  var body: some View {
    VStack {
      RelayInput(value: state.text, placeholder: "", secure: false, maximum: 4,
                 focused: state.focused, selection: state.selection,
                 onSelection: { state.selection = $0 },
                 onEdit: { state.text = $0; state.edits.append($0) },
                 onFocus: { state.focused = $0 })
        .environment(\.relayReturnKey, SubmitLabelType.send.legacyReturnKey)
        .environment(\.relaySubmit, { state.submissions += 1 })
      RelayInput(value: "test", placeholder: "", secure: true, maximum: nil, focused: false,
                 onEdit: { _ in }, onFocus: { _ in })
    }
  }
}

@main
@MainActor
final class SmokeDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  private let state = FormState()
  private let chart: UIViewController = UIHostingController(rootView: RelayUsage(props: ChartProps()).background(Color.white))
  private var started = false

  func application(_ app: UIApplication,
                   didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    let window = UIWindow(frame: UIScreen.main.bounds)
    let root = UIViewController()
    window.rootViewController = root
    self.window = window
    let form = UIHostingController(rootView: FormView(state: state))
    for (controller, y) in [(chart, 80), (form as UIViewController, 220)] {
      root.addChild(controller)
      root.view.addSubview(controller.view)
      controller.view.frame = CGRect(x: 20, y: CGFloat(y), width: 240, height: 120)
      controller.didMove(toParent: root)
    }
    window.makeKeyAndVisible()
    return true
  }

  private func fields(in view: UIView) -> [UITextField] {
    if let field = view as? UITextField { return [field] }
    return view.subviews.flatMap { fields(in: $0) }
  }

  private func pixel(_ x: Int, _ y: Int) -> [UInt8] {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
      chart.view.drawHierarchy(in: chart.view.bounds.offsetBy(dx: -CGFloat(x), dy: -CGFloat(y)), afterScreenUpdates: true)
    }
    var color = [UInt8](repeating: 0, count: 4)
    color.withUnsafeMutableBytes { bytes in
      let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return color
  }

  private func finish(_ result: String) {
    let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("result")
    try! "\(result) on iOS \(UIDevice.current.systemVersion)\n".write(to: path, atomically: true, encoding: .utf8)
  }

  private func settle() async { try? await Task.sleep(nanoseconds: 400_000_000) }

  func applicationDidBecomeActive(_ application: UIApplication) {
    guard !started else { return }
    started = true
    Task { @MainActor in
      await settle()
      let inputs = fields(in: window!)
      guard inputs.count == 2, let normal = inputs.first(where: { !$0.isSecureTextEntry }),
            let password = inputs.first(where: { $0.isSecureTextEntry }),
            password.autocorrectionType == .no, normal.returnKeyType == .send else {
        return finish("FAIL input traits")
      }
      state.focused = true
      await settle()
      state.text = "中👩🏽‍💻e\u{301}文"
      await settle()
      state.selection = ["start": 1, "end": 3]
      await settle()
      guard normal.isFirstResponder, state.edits.isEmpty, let selection = normal.selectedTextRange,
            normal.text(in: selection) == "👩🏽‍💻e\u{301}" else {
        return finish("FAIL focus, JS echo or UTF-16 selection")
      }
      normal.text = "👨‍👩‍👧‍👦测试通过"
      normal.sendActions(for: .editingChanged)
      await settle()
      guard state.edits == ["👨‍👩‍👧‍👦测试通"], normal.text == state.edits.first else {
        return finish("FAIL Character limit or editingChanged")
      }
      _ = normal.delegate?.textFieldShouldReturn?(normal)
      await settle()
      guard !state.focused, state.submissions == 1 else { return finish("FAIL submit") }
      for style in [UIUserInterfaceStyle.light, .dark] {
        window?.overrideUserInterfaceStyle = style
        await settle()
        let top = pixel(40, 20), base = pixel(40, 95), empty = pixel(120, 95), last = pixel(200, 95)
        guard top[2] > top[0], base[0] > base[2], empty.prefix(3).allSatisfy({ $0 > 240 }),
              last[1] > last[0] else { return finish("FAIL bars \(style.rawValue) \(top) \(base) \(empty) \(last)") }
      }
      exerciseRelaySheet(window!.rootViewController!) { result in
        self.finish(result + " · focus, password, graphemes, submit and stacked bars in light and dark mode")
      }
    }
  }
}
