import Foundation

// The SwiftPM target runs independently of the app's CocoaPods build.
// State never escapes by reference. The scheduler also has an explicitly
// unchecked batch of JS callbacks whose lifetimes it manages separately.
final class RelayJSILock<State> {
  private let lock = NSLock()
  private var state: State

  init(uncheckedState: State) {
    state = uncheckedState
  }

  convenience init(initialState: State) where State: Sendable {
    self.init(uncheckedState: initialState)
  }

  func withLockUnchecked<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body(&state)
  }

  func withLock<Result: Sendable>(_ body: @Sendable (inout State) throws -> Result) rethrows -> Result
    where State: Sendable {
    try withLockUnchecked(body)
  }
}

// Synchronization covers all reads and writes, including the cache counter.
extension RelayJSILock: @unchecked Sendable where State: Sendable {}

// Exactly the ASCII identifier language used by Expo's JS class factory.
func relayJSIIdentifier(_ name: String) -> Bool {
  func initial(_ byte: UInt8) -> Bool {
    byte == 36 || byte == 95 || (65...90).contains(byte) || (97...122).contains(byte)
  }
  let bytes = name.utf8
  guard let first = bytes.first, initial(first) else { return false }
  return bytes.dropFirst().allSatisfy { initial($0) || (48...57).contains($0) }
}
