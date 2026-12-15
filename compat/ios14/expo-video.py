"""Backport the AVFoundation calls in the Expo Video sources in a disposable iOS build."""
import json
from pathlib import Path
import sys


def adapt(root):
    package = json.loads((root / "package.json").read_text())
    if (package["name"], package["version"]) != ("expo-video", "58.0.14"):
        raise ValueError("Review the video adapter for the new Expo release")
    ios = root / "ios"
    edits = {}

    def replace(file, before, after, count=1):
        path = ios / (file + ".swift")
        if path not in edits:
            edits[path] = path.read_text()
        if edits[path].count(before) != count:
            raise ValueError(f"Unexpected {file} source at {before!r}")
        edits[path] = edits[path].replace(before, after)

    replace("VideoPlayerItem", """let (_, _, _, _, _, characteristics) = try await asset.load(
        .duration,
        .preferredTransform,
        .isPlayable,
        .hasProtectedContent,
        .tracks,
        .availableMediaCharacteristicsWithMediaSelectionOptions
      )""", "let characteristics = try await asset.t3PreparePlayback()")
    for name in ["VideoPlayerItem", "VideoPlayerObserver"]:
        replace(name, ".loadTracks(withMediaType:", ".t3Tracks(withMediaType:")
    for name, uses in [("VideoPlayerItem", 1), ("VideoPlayerAudioTracks", 3), ("VideoPlayerSubtitles", 2)]:
        replace(name, ".loadMediaSelectionGroup(for:", ".t3MediaGroup(for:", uses)
        if name != "VideoPlayerItem":
            replace(name, ".load(.availableMediaCharacteristicsWithMediaSelectionOptions)", ".t3Characteristics()")
    replace("NowPlayingManager", "mediaItem.asset.loadMetadata(for:", "mediaItem.asset.t3Metadata(for:")

    for key, function in [("isPlayable", "t3Playable"), ("nominalFrameRate", "t3FrameRate"),
                          ("estimatedDataRate", "t3DataRate"), ("naturalSize", "t3Size")]:
        replace("Records/Tracks", f"assetTrack.load(.{key})", f"assetTrack.{function}()")
    # Color metadata already resolves to the Expo values. Avoid the system
    # constants introduced in 15, keeping PQ, HLG and SDR distinct on 14.
    replace("Utils/AvAssetTrack+VideoTracks", "load(.formatDescriptions)", "t3Formats()", 3)
    replace("Utils/AvAssetTrack+VideoTracks", "var avVideoRange: AVVideoRange", "var avVideoRange: VideoRange")
    replace("Records/Tracks", "VideoRange.from(videoRange: await assetTrack.avVideoRange)",
            "await assetTrack.avVideoRange")
    replace("Enums/VideoRange", "  static func from(videoRange range:", "  @available(iOS 15.0, *)\n  static func from(videoRange range:")
    # The existing HLS playlist reader runs below iOS 26.
    replace("Utils/AVAssetVariant+VideoTracks", "extension AVAssetVariant.",
            "@available(iOS 15.0, *)\nextension AVAssetVariant.")

    replace("OrientationAVPlayerViewController",
            "    windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: fullscreenOrientation))",
            """    if #available(iOS 16.0, *) {
      windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: fullscreenOrientation))
    } else {
      UIViewController.attemptRotationToDeviceOrientation()
    }""")
    for name, statement in [
        ("OrientationAVPlayerViewControllerWrapper",
         "newController.canStartPictureInPictureAutomaticallyFromInline = oldController.canStartPictureInPictureAutomaticallyFromInline"),
        ("VideoView", "playerViewController.canStartPictureInPictureAutomaticallyFromInline = startPictureInPictureAutomatically")
    ]:
        replace(name, statement, "if #available(iOS 14.2, *) { " + statement + " }")

    # On iOS 14 disconnect the video output for background audio. Reconnect
    # only the original player if the view has not switched sources.
    replace("VideoManager", "  func onAppForegrounded() {", """  private let detached = NSMapTable<AVPlayerViewController, AVPlayer>.weakToWeakObjects()

  func onAppForegrounded() {
    if #unavailable(iOS 15.0) {
      for videoView in videoViews.allObjects {
        let controller = videoView.playerViewController
        if controller.player == nil, let ref = detached.object(forKey: controller), ref === videoView.player?.ref {
          controller.player = ref
        }
      }
      detached.removeAllObjects()
    }""")
    replace("VideoManager", "        player.ref.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible",
            """        if #available(iOS 15.0, *) {
          player.ref.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        } else {
          let controller = videoView.playerViewController
          if !controller.isInPictureInPicture, controller.player === player.ref {
            detached.setObject(player.ref, forKey: controller)
            controller.player = nil
          }
        }""")
    replace("VideoManager", "        player.ref.audiovisualBackgroundPlaybackPolicy = .pauses",
            "        if #available(iOS 15.0, *) { player.ref.audiovisualBackgroundPlaybackPolicy = .pauses }")

    helper = Path(__file__).with_name("VideoAssetLoading.swift")
    output = ios / helper.name
    if output.exists():
        raise ValueError("Expected a fresh Expo Video checkout")
    edits[output] = helper.read_text()
    for path, source in edits.items():
        # pnpm may hard-link files from its store. Never modify a linked inode.
        staged = path.with_suffix(".swift.tmp")
        with staged.open("x") as target:
            target.write(source)
        staged.replace(path)
    print(f"Adapted {len(edits)-1} Expo Video sources for iOS 14")


if __name__ == "__main__":
    adapt(Path(sys.argv[1]).resolve())
