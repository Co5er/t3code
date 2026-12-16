import Foundation

extension Date {
  func relayTimestamp(fractional: Bool = false) -> String {
    if #available(iOS 15.0, macOS 12.0, *) {
      return ISO8601Format(.init(includingFractionalSeconds: fractional))
    }
    return legacyMetricTimestamp(fractional: fractional)
  }

  // Foundation formatters are mutable. Keep this one local to the thread
  // that records metrics and avoid constructing a formatter on every event.
  func legacyMetricTimestamp(fractional: Bool) -> String {
    Self.legacyMetricFormatter(fractional: fractional).string(from: self)
  }

  static func relayMetricDate(from timestamp: String) -> Date? {
    if #available(iOS 15.0, macOS 12.0, *),
       let date = try? ISO8601FormatStyle().parse(timestamp) {
      return date
    }
    return legacyMetricDate(from: timestamp)
  }

  static func legacyMetricDate(from timestamp: String) -> Date? {
    legacyMetricFormatter(fractional: timestamp.contains(".")).date(from: timestamp)
  }

  private static func legacyMetricFormatter(fractional: Bool) -> ISO8601DateFormatter {
    let key = fractional ? "expo.metrics.timestamp.ms" : "expo.metrics.timestamp"
    let cache = Thread.current.threadDictionary
    if let formatter = cache[key] as? ISO8601DateFormatter {
      return formatter
    }
    let formatter = ISO8601DateFormatter()
    if fractional { formatter.formatOptions.insert(.withFractionalSeconds) }
    cache[key] = formatter
    return formatter
  }
}
