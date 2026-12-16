import SwiftUI

// T3 supplies a row for every provider and day, including zero-usage days.
// Preserve chronological input order and stack each day's colors from the base.
struct RelayDay {
  let key: String
  var segments: [ChartDataPoint]
  var total: Double { segments.reduce(0) { $0 + $1.y } }

  static func group(_ points: [ChartDataPoint]) -> [RelayDay] {
    var result: [RelayDay] = []
    var index: [String: Int] = [:]
    for point in points {
      let key = point.xValue
      let position = index[key] ?? result.count
      if position == result.count {
        index[key] = position
        result.append(RelayDay(key: key, segments: []))
      }
      if point.y.isFinite && point.y > 0 { result[position].segments.append(point) }
    }
    return result
  }
}

struct RelayUsage: View {
  @ObservedObject var props: ChartProps
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  var body: some View {
    let days = RelayDay.group(props.data)
    let peak = days.map(\.total).max() ?? 0
    GeometryReader { proxy in
      let step = proxy.size.width / CGFloat(max(1, days.count))
      let width = min(step, props.barStyle?.width.map { CGFloat($0) } ?? step * 0.78)
      let scale = peak > 0 ? proxy.size.height / CGFloat(peak) : 0
      HStack(alignment: .bottom, spacing: 0) {
        ForEach(days, id: \.key) { day in
          VStack(spacing: 0) {
            ForEach(Array(day.segments.indices.reversed()), id: \.self) { index in
              let segment = day.segments[index]
              (segment.color ?? Color.accentColor)
                .frame(width: width, height: CGFloat(segment.y) * scale)
            }
          }
          .clipShape(RoundedRectangle(cornerRadius: CGFloat(props.barStyle?.cornerRadius ?? 0)))
          .frame(width: step, height: proxy.size.height, alignment: .bottom)
          .accessibilityElement(children: .ignore)
          .accessibility(label: Text(day.key))
          .accessibility(value: Text(NSNumber(value: day.total).stringValue))
        }
      }
      .animation(props.animate && !reducedMotion ? .easeInOut : nil, value: days.map(\.total))
    }
  }
}
