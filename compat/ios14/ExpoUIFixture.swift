// SDK-only bridge signatures. Compiled outside the app, without Hermes or CocoaPods.
// All the controls, modifiers, Apple types and availability checks use real source.
@_exported import SwiftUI
@_exported import UIKit

public typealias Dict = [String: Any]
public typealias ModifierArray = [Dict]
public protocol Enumerable {}
public protocol Record { init() }
public extension Record {
  init(from params: Dict, appContext: AppContext) throws { self.init() }
}
@propertyWrapper public struct Field<Value> {
  public var wrappedValue: Value { get { fatalError() } set {} }
  public init() {}
  public init(wrappedValue: Value) {}
}
public struct Either<A, B> { public func get<T>() -> T? { nil } }
public class AppContext {}
public struct Logger {
  public func warn(_ message: String) {}
}
public let log = Logger()
public struct EventDispatcher {
  public init() {}
  public func callAsFunction(_ body: Dict = [:]) {}
}
public final class ObservableState: ObservableObject {
  @Published public var value: Any?
  public init(value: Any?) { self.value = value }
}
public final class WorkletCallback { public func invoke(arguments: [Any]) {} }
public enum ExpoSwiftUI {
  public protocol View: SwiftUI.View {}
  public protocol FocusableView {}
  public protocol AnyChild {
    var id: String { get }
    var childView: any SwiftUI.View { get }
  }
  open class ViewProps: ObservableObject {
    public var children: [any AnyChild]?
    public var shadowNodeProxy: Any?
    public var modifiers: ModifierArray?
  }
}
open class UIBaseViewProps: ExpoSwiftUI.ViewProps {}
public struct TextView: SwiftUI.View {
  public func buildText() -> Text { Text("") }
  public var body: some SwiftUI.View { buildText() }
}
public extension ExpoSwiftUI.View {
  func Children() -> some SwiftUI.View { EmptyView() }
}
public extension SwiftUI.View {
  func publishZeroContentOrigin(_ proxy: Any?) -> some SwiftUI.View { self }
  @ViewBuilder func `if`<V: SwiftUI.View>(_ condition: Bool, transform: (Self) -> V) -> some SwiftUI.View {
    if condition { transform(self) } else { self }
  }
}
