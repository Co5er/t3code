# Run against the disposable Expo prebuild, never the developer's global CocoaPods install.
require "json"
require "xcodeproj"

Dir.chdir(File.expand_path("../../apps/mobile/ios", __dir__)) do
  project_path = Dir.glob("*.xcodeproj").fetch(0)
  project = Xcodeproj::Project.open(project_path)
  app = project.targets.find { |target| target.product_type == "com.apple.product-type.application" }
  abort "Refusing to retarget an unrelated app" unless app && app.build_configurations.all? do |c|
    c.build_settings["PRODUCT_BUNDLE_IDENTIFIER"] == "dev.co5er.relay14.modern"
  end

  # expo-build-properties validates against SDK 58's stock prebuild. Change the
  # generated project and compile the dependencies from source together.
  properties = JSON.parse(File.read("Podfile.properties.json"))
  properties.merge!("ios.deploymentTarget" => "14.0", "ios.buildReactNativeFromSource" => "true",
                    "EXPO_USE_PRECOMPILED_MODULES" => "false")
  podfile = File.read("Podfile")
  marker = "require_relative '../../../compat/ios14/native'"
  unless podfile.include?(marker)
    abort "Expected SDK 58 prebuild" unless podfile.include?("react_native_post_install(")
    # Clerk's podspec registers its iOS 17 Swift packages before Expo drops
    # the incompatible pod. This direct-pairing build has no Clerk account.
    abort "Missing Expo autolinking" unless podfile.sub!(
      /^  use_expo_modules!$/,
      "  use_expo_modules!(exclude: ['@clerk/expo-native-components'])"
    )
    File.write("Podfile", "#{marker}\n#{podfile}")
  end
  File.write("Podfile.properties.json", JSON.pretty_generate(properties))
  (project.build_configurations + app.build_configurations).each do |config|
    config.build_settings["IPHONEOS_DEPLOYMENT_TARGET"] = "14.0"
  end
  project.save
end
