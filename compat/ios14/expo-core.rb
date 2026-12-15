# Apply only to a disposable install. Replace files atomically to avoid
# modifying the pnpm store via hard links.
require "json"
require "tempfile"

root = File.realpath(ARGV.fetch(0))
package = JSON.parse(File.read(File.join(root, "package.json")))
abort "Expected expo-modules-core 58.1.0" unless
  package.values_at("name", "version") == ["expo-modules-core", "58.1.0"]

def overlay(root, file)
  path = File.join(root, "ios", file)
  source = File.read(path).gsub("\r\n", "\n")
  yield source
  Tempfile.create("ios14", File.dirname(path)) do |tmp|
    tmp.write(source)
    tmp.close
    File.rename(tmp.path, path)
  end
end

overlay(root, "Core/Coding/JavaScriptCodable+Color.swift") do |source|
  patterns = File.read(File.join(__dir__, "ExpoColorPatterns.swift"))
  abort "Unexpected Expo color decoder" unless source.sub!("import RegexBuilder", "import Foundation") &&
    source.sub!(%r{// MARK: - CSS Color Function Regex Patterns.*?(?=// MARK: - CSS Color Function Parsers)}m) {
      patterns.sub("import Foundation", "") + "\n"
    } && source.scan(".wholeMatch(of:").size == 5
  source.gsub!(".wholeMatch(of:", ".relayColorMatch(of:")
end

overlay(root, "Utilities/SceneGeometry.swift") do |source|
  line = "    return windowScene(for: view)?.effectiveGeometry.interfaceOrientation ?? .unknown"
  abort "Unexpected Expo scene lookup" unless source.sub!(line, <<~SWIFT.chomp.lines.map { |l| "    #{l}" }.join)
    if #available(iOS 16.0, *) {
      return windowScene(for: view)?.effectiveGeometry.interfaceOrientation ?? .unknown
    }
    return windowScene(for: view)?.interfaceOrientation ?? .unknown
  SWIFT
end

overlay(root, "DevTools/ExpoRequestInterceptorProtocol.swift") do |source|
  # iOS 14 has only the session delegate. Keep task-level overrides on newer OS versions.
  before = /      let originalSession = originalTask\.value\(forKey: "session"\) as\? URLSession,\n      let delegate = originalTask\.delegate .*? else \{/
  abort "Unexpected Expo upload callback" unless source.sub!(before, <<~SWIFT.chomp.lines.map { |l| "    #{l}" }.join)
      let originalSession = originalTask.value(forKey: "session") as? URLSession else {
      return
    }
    let taskDelegate: URLSessionTaskDelegate?
    if #available(iOS 15.0, *) {
      taskDelegate = originalTask.delegate
    } else {
      taskDelegate = nil
    }
    guard let delegate = taskDelegate ?? (originalSession.delegate as? URLSessionTaskDelegate) else {
  SWIFT
end
