# Loaded only in the iOS 14 worktree's generated Podfile.
ENV["RCT_USE_RN_DEP"] = "0"
ENV["RCT_USE_PREBUILT_RNCORE"] = "0"
ENV["RCT_BUILD_HERMES_FROM_SOURCE"] = "true"
ENV["EXPO_USE_PRECOMPILED_MODULES"] = "0"

# GtReactNative and the generated targets use the RN helper both when
# evaluating podspecs and when post_install reconciles deployment targets.
require_relative "../../apps/mobile/node_modules/react-native/scripts/cocoapods/helpers"
module RelayReactMinimum
  def min_ios_version_supported
    "14.0"
  end
end
Helpers::Constants.singleton_class.prepend(RelayReactMinimum)

# CocoaPods checks minimum versions during resolution, before post_install.
# Limit the experiment to the mobile source dependencies. Unknown native SDKs
# keep their declared constraints and must be reviewed if resolution fails.
module RelaySourceTarget
  def deployment_target(platform_name)
    declared = super
    return declared unless platform_name.to_s == "ios" && declared
    # EXUpdates resolves its EAS metadata pod even with OTA updates disabled.
    return declared unless root.name == "EASClient" ||
      root.name.match?(/\A(React|RCT|Yoga|hermes-engine|Expo|EX[A-Z]|RN|T3|react-native-|fmt\z|glog\z|boost\z|DoubleConversion\z|SocketRocket\z|fast_float\z|FBLazyVector\z|FBReactNativeSpec\z|Nitro)/)
    Gem::Version.new(declared.to_s) > Gem::Version.new("14.0") ? "14.0" : declared
  end
end

Pod::Specification.prepend(RelaySourceTarget)
