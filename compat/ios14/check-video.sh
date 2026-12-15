#!/usr/bin/env bash
# Test the same pinned sources and T3 patch as the app without a React Native build.
set -euo pipefail
probe="$(mktemp -d)"
package="$probe/expo-video"
mkdir "$package"
digest="$(awk '/^  expo-video@58[.]0[.]14:$/ {getline; sub(/}$/, "", $3); print $3; exit}' pnpm-lock.yaml)"
curl -fsSL --retry 3 https://registry.npmjs.org/expo-video/-/expo-video-58.0.14.tgz -o "$probe/video.tgz"
test "sha512-$(openssl dgst -sha512 -binary "$probe/video.tgz" | openssl base64 -A)" = "$digest"
tar -xzf "$probe/video.tgz" --strip-components=1 -C "$package"
patch -d "$package" -p1 -F 0 < patches/expo-video@58.0.14.patch
python3 compat/ios14/expo-video.py "$package"
ios="$package/ios"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
swift=(xcrun --sdk iphoneos swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-ios14.0)
# Check the actual video track readers, HLS parser and audio/subtitle selection
# against AVFoundation. Only stand in for Expo's record/event and owner types.
cat > "$probe/ExpoProbe.swift" <<'SWIFT'
@_exported import AVKit
public protocol Record {}
public protocol Enumerable {}
@propertyWrapper public struct Field<Value> {
  public var wrappedValue: Value
  public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
SWIFT
"${swift[@]}" -emit-module -module-name ExpoModulesCore "$probe/ExpoProbe.swift" \
  -emit-module-path "$probe/ExpoModulesCore.swiftmodule"
cat > "$probe/Owner.swift" <<'SWIFT'
import AVKit
struct VideoSource { let uri: URL?; let headers: [String:String]? }
typealias VideoAsset = AVURLAsset
extension AVURLAsset {
  convenience init(url: URL, videoSource: VideoSource) { self.init(url: url) }
  var effectivePlaybackURL: URL { url }
  var effectiveContentType: ContentType { .auto }
  func prepareForLoadingIfNeeded() async throws {}
}
struct ProbeLog { func warn(_ message: String) {} }
let log = ProbeLog()
struct Context { let jsLogger = ProbeLog() }
class VideoPlayer {
  let ref = AVPlayer()
  var appContext: Context?
  var staysActiveInBackground = false
  func reloadIfFailed() {}
}
struct AudioTracksChangedEventPayload { let availableAudioTracks, oldAvailableAudioTracks: [AudioTrack] }
struct SubtitleTracksChangedEventPayload { let availableSubtitleTracks, oldAvailableSubtitleTracks: [SubtitleTrack] }
struct PictureInPictureUnsupportedException: Error {}
enum SceneGeometry {
  static func windowScene(for view: UIView) -> UIWindowScene? { view.window?.windowScene }
}
SWIFT
# Include the patched player lifecycle methods without the unrelated audio
# session manager. Keep the actual system controller for PiP and rotation.
cat > "$probe/Lifecycle.swift" <<'SWIFT'
import AVKit
final class VideoView {
  var player: VideoPlayer?
  let playerViewController: OrientationAVPlayerViewController
  init(_ controller: OrientationAVPlayerViewController) { playerViewController = controller }
SWIFT
sed -n '/^  var startPictureInPictureAutomatically = false {/,/^  }$/p' "$ios/VideoView.swift" >> "$probe/Lifecycle.swift"
cat >> "$probe/Lifecycle.swift" <<'SWIFT'
  func copyPiP(_ oldController: AVPlayerViewController, _ newController: AVPlayerViewController) {
SWIFT
sed -n '/newController.canStartPictureInPictureAutomaticallyFromInline/p' "$ios/OrientationAVPlayerViewControllerWrapper.swift" >> "$probe/Lifecycle.swift"
cat >> "$probe/Lifecycle.swift" <<'SWIFT'
  }
}
class VideoManager {
  let videoViews = NSHashTable<VideoView>.weakObjects()
  func reloadPlayers(_ reload: @escaping (VideoPlayer) -> Void) {}
SWIFT
sed -n '/^  private let detached = /,/^  }$/p; /^  func onAppBackgrounded()/,/^  }$/p' "$ios/VideoManager.swift" >> "$probe/Lifecycle.swift"
echo '}' >> "$probe/Lifecycle.swift"
# CocoaPods normally imports Foundation and CoreMedia through the prefix header.
{ echo 'import AVKit'; cat "$ios/Utils/FourCharCode+toString.swift"; } > "$probe/FourCC.swift"
{ echo 'import Foundation'; cat "$ios/Utils/HlsUriUtils.swift"; } > "$probe/HLS.swift"
"${swift[@]}" -typecheck -whole-module-optimization -I "$probe" \
  "$probe/Owner.swift" "$probe/Lifecycle.swift" "$probe/FourCC.swift" "$probe/HLS.swift" \
  "$ios/VideoAssetLoading.swift" "$ios/VideoLoadingActor.swift" "$ios/VideoPlayerItem.swift" \
  "$ios/VideoPlayerAudioTracks.swift" "$ios/VideoPlayerSubtitles.swift" \
  "$ios/Enums/VideoRange.swift" "$ios/Enums/ContentType.swift" "$ios/Enums/KeepFullscreenOnPiPStopBehavior.swift" \
  "$ios/Records/Tracks.swift" "$ios/Records/VideoSize.swift" "$ios/OrientationAVPlayerViewController.swift" \
  "$ios/Utils/AVAssetVariant+VideoTracks.swift" "$ios/Utils/AvAssetTrack+VideoTracks.swift"
echo "iOS 14 AVFoundation API checks passed"
xcrun swiftc -swift-version 5 "$ios/VideoAssetLoading.swift" compat/ios14/check-video.swift -o "$probe/check-video"
"$probe/check-video"
