import AVFoundation

// Keep AVFoundation's work off the caller's thread. An asset can be shared by
// playback, subtitles and Now Playing, so a cancelled reader must not cancel
// loading for everyone else.
extension AVAsynchronousKeyValueLoading {
  func t3LoadKeys(_ keys: [String]) async throws {
    try Task.checkCancellation()
    await withCheckedContinuation { ready in
      loadValuesAsynchronously(forKeys: keys) { ready.resume() }
    }
    try Task.checkCancellation()
    for key in keys {
      var error: NSError?
      let status = statusOfValue(forKey: key, error: &error)
      if status == .cancelled { throw CancellationError() }
      if status != .loaded { throw error ?? AVError(.unknown) }
    }
  }
}

extension AVAsset {
  func t3PreparePlayback() async throws -> [AVMediaCharacteristic] {
    if #available(iOS 15.0, macOS 12.0, *) {
      let (_, _, _, _, _, options) = try await load(
        .duration, .preferredTransform, .isPlayable, .hasProtectedContent, .tracks,
        .availableMediaCharacteristicsWithMediaSelectionOptions
      )
      return options
    }
    try await t3LoadKeys(["duration", "preferredTransform", "playable", "hasProtectedContent", "tracks"])
    return try await t3Characteristics()
  }

  func t3Characteristics() async throws -> [AVMediaCharacteristic] {
    if #available(iOS 15.0, macOS 12.0, *) {
      return try await load(.availableMediaCharacteristicsWithMediaSelectionOptions)
    }
    try await t3LoadKeys(["availableMediaCharacteristicsWithMediaSelectionOptions"])
    return availableMediaCharacteristicsWithMediaSelectionOptions
  }

  func t3MediaGroup(for characteristic: AVMediaCharacteristic) async throws -> AVMediaSelectionGroup? {
    if #available(iOS 15.0, macOS 12.0, *) {
      return try await loadMediaSelectionGroup(for: characteristic)
    }
    _ = try await t3Characteristics()
    return mediaSelectionGroup(forMediaCharacteristic: characteristic)
  }

  func t3Tracks(withMediaType type: AVMediaType) async throws -> [AVAssetTrack] {
    if #available(iOS 15.0, macOS 12.0, *) { return try await loadTracks(withMediaType: type) }
    try await t3LoadKeys(["tracks"])
    return tracks(withMediaType: type)
  }

  func t3Metadata(for format: AVMetadataFormat) async throws -> [AVMetadataItem] {
    if #available(iOS 15.0, macOS 12.0, *) { return try await loadMetadata(for: format) }
    try await t3LoadKeys(["availableMetadataFormats"])
    return metadata(forFormat: format)
  }
}

extension AVAssetTrack {
  func t3Formats() async throws -> [CMFormatDescription] {
    if #available(iOS 15.0, macOS 12.0, *) { return try await load(.formatDescriptions) }
    try await t3LoadKeys(["formatDescriptions"])
    guard let formats = formatDescriptions as? [CMFormatDescription] else { throw AVError(.fileFormatNotRecognized) }
    return formats
  }

  func t3Playable() async throws -> Bool {
    if #available(iOS 15.0, macOS 12.0, *) { return try await load(.isPlayable) }
    try await t3LoadKeys(["playable"])
    return isPlayable
  }

  func t3FrameRate() async throws -> Float {
    if #available(iOS 15.0, macOS 12.0, *) { return try await load(.nominalFrameRate) }
    try await t3LoadKeys(["nominalFrameRate"])
    return nominalFrameRate
  }

  func t3DataRate() async throws -> Float {
    if #available(iOS 15.0, macOS 12.0, *) { return try await load(.estimatedDataRate) }
    try await t3LoadKeys(["estimatedDataRate"])
    return estimatedDataRate
  }

  func t3Size() async throws -> CGSize {
    if #available(iOS 15.0, macOS 12.0, *) { return try await load(.naturalSize) }
    try await t3LoadKeys(["naturalSize"])
    return naturalSize
  }
}
