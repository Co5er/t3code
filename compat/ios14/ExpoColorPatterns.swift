// Replaces the RegexBuilder block in ExpoModulesCore's color decoder on iOS 14.
// Preserve the five captures expected by its existing RGB, HSL and HWB converters.
import Foundation

private func colorPattern(_ name: String, commas: Bool, rgb: Bool = false) -> NSRegularExpression {
  let number = #"[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)"#
  let component = "(" + number + "%?)"
  let first = rgb ? component : "(" + number + ")"
  let next = rgb ? component : first + "%"
  let separator = commas ? #"\s*,\s*"# : #"\s+"#
  let alpha = commas ? separator : #"\s*/\s*"#
  let body = [first, next, next].joined(separator: separator)
  let pattern = #"\A"# + name + #"\(\s*"# + body + "(?:" + alpha + component + #")?\s*\)\z"#
  return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
}

private let rgbCommaRegex = colorPattern("rgba?", commas: true, rgb: true)
private let rgbSpaceRegex = colorPattern("rgba?", commas: false, rgb: true)
private let hslCommaRegex = colorPattern("hsla?", commas: true)
private let hslSpaceRegex = colorPattern("hsla?", commas: false)
private let hwbRegex = colorPattern("hwb", commas: false)

private extension String {
  func relayColorMatch(of regex: NSRegularExpression) -> (Substring, Substring, Substring, Substring, Substring?)? {
    let range = NSRange(startIndex..<endIndex, in: self)
    guard let result = regex.firstMatch(in: self, range: range) else { return nil }
    func capture(_ index: Int) -> Substring? {
      guard let span = Range(result.range(at: index), in: self) else { return nil }
      return self[span]
    }
    guard let first = capture(1), let second = capture(2), let third = capture(3) else { return nil }
    return (self[...], first, second, third, capture(4))
  }
}
