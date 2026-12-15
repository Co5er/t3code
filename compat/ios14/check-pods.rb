# Give the backported modules a separate result against the real Expo runtime.
# Both builds share the workspace and derived data. Nothing is removed from the
# app scheme, even if its other dependencies fail after this check.
require "xcodeproj"

pods = Xcodeproj::Project.open("Pods/Pods.xcodeproj")
native = Xcodeproj::XCScheme.new
targets = %w[T3TerminalNative T3PreviewTunnel T3NativeControls T3ComposerEditor T3ReviewDiffNative ExpoVideo]
targets.each do |name|
  target = pods.targets.find { |candidate| candidate.name == name }
  abort "Missing native target #{name}" unless target
  native.add_build_target(target)
end
native.save_as(pods.path, "RelayNativeChecks")
puts "Checking #{targets.join(', ')}"
