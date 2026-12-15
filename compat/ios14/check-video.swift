import AVFoundation
import Foundation

// Exercise the pre-iOS 15 key-loading implementation on a local media file.
// The input never contacts a remote server and has a known length.
@main
private enum CheckVideo {
  static func main() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
      let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
      let file = try AVAudioFile(forWriting: url, settings: format.settings)
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
      buffer.frameLength = 8000
      buffer.floatChannelData![0].update(repeating: 0, count: 8000)
      try file.write(from: buffer)
    }
    let asset = AVURLAsset(url: url)
    try await asset.t3LoadKeys([
      "duration", "preferredTransform", "playable", "hasProtectedContent", "tracks",
      "availableMediaCharacteristicsWithMediaSelectionOptions", "availableMetadataFormats"
    ])
    precondition(asset.isPlayable && abs(asset.duration.seconds - 1) < 0.01)
    let tracks = asset.tracks(withMediaType: .audio)
    precondition(tracks.count == 1)
    try await tracks[0].t3LoadKeys(["playable", "formatDescriptions", "estimatedDataRate"])
    precondition(!tracks[0].formatDescriptions.isEmpty)
    let item = AVURLAsset(url: url.deletingLastPathComponent().appendingPathComponent("missing-\(UUID()).mov"))
    do {
      try await item.t3LoadKeys(["tracks"])
      fatalError("A missing media file should fail")
    } catch {}
    print("AVFoundation loaded media keys, a one-second track and format descriptions, and rejected a missing file")
  }
}
