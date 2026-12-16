import SwiftUI

private struct PushKey: EnvironmentKey {
  static let defaultValue: ((String) -> Void)? = nil
}
private struct SplitStyleKey: EnvironmentKey {
  static let defaultValue: NavigationSplitViewStyleOptions = .automatic
}
extension EnvironmentValues {
  var relayPush: ((String) -> Void)? {
    get { self[PushKey.self] }
    set { self[PushKey.self] = newValue }
  }
  var relaySplitStyle: NavigationSplitViewStyleOptions {
    get { self[SplitStyleKey.self] }
    set { self[SplitStyleKey.self] = newValue }
  }
}

// Each level owns a single native push. Popping to a parent truncates the JS
// path, including when the user completes a back swipe.
struct LegacyRouteLevel: View {
  let depth: Int
  @Binding var path: [String]
  let page: AnyView
  let destination: (String) -> AnyView

  private var active: Binding<Bool> {
    Binding(get: { path.count > depth }, set: { open in
      if !open, path.count > depth { path = Array(path.prefix(depth)) }
    })
  }

  @ViewBuilder private var next: some View {
    if path.indices.contains(depth) {
      let value = path[depth]
      AnyView(LegacyRouteLevel(depth: depth + 1, path: $path,
                               page: destination(value), destination: destination))
        .id(value)
    }
  }

  var body: some View {
    page.environment(\.relayPush, { value in path = Array(path.prefix(depth)) + [value] })
      .background(NavigationLink(destination: next, isActive: active) {
        EmptyView()
      }.hidden())
  }
}

struct RelayColumns: View {
  @ObservedObject var props: NavigationSplitViewProps
  @Binding var visibility: NavigationSplitViewVisibilityOptions
  @Binding var compact: NavigationSplitViewColumnOptions
  @Environment(\.horizontalSizeClass) private var horizontal
  @Environment(\.relaySplitStyle) private var style

  private var current: NavigationSplitViewColumnOptions {
    props.preferredCompactColumn ?? compact
  }
  private var showing: NavigationSplitViewVisibilityOptions {
    props.columnVisibility ?? visibility
  }
  private func show(_ column: NavigationSplitViewColumnOptions) {
    if current != column {
      if props.preferredCompactColumn == nil { compact = column }
      props.onPreferredCompactColumnChange(["column": column.rawValue])
    }
    let mode: NavigationSplitViewVisibilityOptions = column == .detail ? .detailOnly : .all
    if showing != mode {
      if props.columnVisibility == nil { visibility = mode }
      props.onColumnVisibilityChange(["visibility": mode.rawValue])
    }
  }

  private func switcher(_ column: NavigationSplitViewColumnOptions, _ icon: String) -> some View {
    SwiftUI.Button(action: { show(column) }) { Image(systemName: icon).padding(10) }
      .accessibility(label: Text(column.rawValue))
      .accessibility(addTraits: current == column ? .isSelected : [])
  }

  var body: some View {
    let sidebar = props.children?.slot("sidebar")
    let middle = props.children?.slot("content")
    let detail = props.children?.slot("detail")
    VStack(spacing: 0) {
      HStack {
        switcher(.sidebar, "sidebar.left")
        if middle != nil { switcher(.content, "list.bullet") }
        switcher(.detail, "doc.text")
        Spacer()
      }
      Divider()
      if horizontal == .compact {
        if showing == .detailOnly || current == .detail {
          detail
        } else if current == .content || showing == .doubleColumn {
          if let middle { middle } else { sidebar }
        } else {
          sidebar
        }
      } else {
        HStack(spacing: 0) {
          if showing != .detailOnly {
            if showing != .doubleColumn || middle == nil {
              sidebar.frame(maxWidth: style == .prominentDetail ? 240 : 320)
              Divider()
            }
            if let middle { middle.frame(maxWidth: 340); Divider() }
          }
          detail.frame(maxWidth: .infinity)
        }
      }
    }
  }
}
