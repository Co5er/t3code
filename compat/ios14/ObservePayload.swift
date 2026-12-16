import Foundation

// The module retains getIntegrations() state. Only send a separate object graph
// to the JS runtime, including nested arrays and dictionaries bridged by Expo.
private func relayObservePayload(_ integrations: [String: Any]) throws -> sending [String: [String: Any]] {
  guard JSONSerialization.isValidJSONObject(integrations) else {
    throw CocoaError(.propertyListWriteInvalid)
  }
  let data = try JSONSerialization.data(withJSONObject: integrations)
  guard let snapshot = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    throw CocoaError(.coderReadCorrupt)
  }
  return ["integrations": snapshot]
}
