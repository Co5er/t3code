# Give the backported modules a separate result against the real Expo runtime.
# Both builds share the workspace and derived data. Nothing is removed from the
# app scheme, even if its other dependencies fail after this check.
require "xcodeproj"

pods = Xcodeproj::Project.open("Pods/Pods.xcodeproj")
if ARGV == ["--probes"]
  # Xcode normally stops reporting independent failures after the first pod.
  # Check the largest Apple API surfaces first, using the same build products.
  priority = %w[ExpoNotifications ExpoAudio ExpoCamera ExpoCameraBarcodeScanning ExpoImagePicker
                ExpoApplication ExpoAppMetrics EXUpdates ExpoObserve ExpoUI ExpoWidgets]
  candidates = pods.targets.select do |target|
    target.name.match?(/\A(?:Expo|EX|RN)[A-Za-z0-9]+\z/) &&
      target.respond_to?(:product_type) && target.product_type == "com.apple.product-type.library.static"
  end
  candidates.sort_by { |t| [priority.index(t.name) || priority.length, t.name] }.each do |target|
    scheme = Xcodeproj::XCScheme.new
    scheme.add_build_target(target)
    scheme.save_as(pods.path, "Probe#{target.name}")
    puts target.name
  end
  exit
end

native = Xcodeproj::XCScheme.new
targets = %w[T3TerminalNative T3TailscaleNative T3PreviewTunnel T3NativeControls T3ComposerEditor T3ReviewDiffNative ExpoVideo]
targets += %w[ExpoSymbols ExpoSharing ExpoNotifications ExpoAudio ExpoCamera ExpoCameraBarcodeScanning
              ExpoImagePicker ExpoApplication ExpoAppMetrics ExpoObserve EXUpdates ExpoUI ExpoWidgets]
targets.each do |name|
  target = pods.targets.find { |candidate| candidate.name == name }
  abort "Missing native target #{name}" unless target
  native.add_build_target(target)
end
native.save_as(pods.path, "RelayNativeChecks")
File.write(File.join(ENV.fetch("RUNNER_TEMP"), "native-targets.txt"), targets.join("\n") + "\n")
puts "Checking #{targets.join(', ')}"
