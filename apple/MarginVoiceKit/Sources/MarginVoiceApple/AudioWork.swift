import Foundation

/// Where the calls that can wait on the audio hardware are made.
///
/// Changing the session's category, activating it and starting the engine return only
/// when the route is up. With AirPods that had just connected, that took 5 to 9 seconds per
/// call (field trace and stackshots, iPad, 2026-12-12: "BTAudioPlugin start condition timed
/// out"), and made on the main thread it froze the app for as long: about 16 seconds in a row,
/// with the taps made meanwhile all arriving at once afterwards. So these calls run on a queue of their
/// own (`offMain`) while the main actor waits with `await` and keeps drawing and taking taps.
///
/// One piece of work at a time (`exclusive`), in the order asked: a plan being applied, the
/// engine starting for Play, the engine reconfiguring itself. The engine is not made for two
/// threads at once, so while a call is out (`isCalling`) nobody on the main actor may ask the
/// engine or the session anything: such a call can wait on the same lock. Whoever wants
/// something then (a tap on Play, the position for the progress bar, a route notification)
/// notes it and carries it out in `onFree`.
@MainActor
final class AudioWork {
  private static let queue = DispatchQueue(label: "de.kaikunze.marginvoice.audio-work", qos: .userInitiated)

  /// A piece of work holds the engine (it may be between two calls).
  private(set) var isBusy = false
  /// A call is out on the audio queue right now.
  private(set) var isCalling = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  /// Just before a call goes out: the last moment to ask the engine something.
  var beforeCall: (() -> Void)?
  /// The last piece of work is done and none is waiting.
  var onFree: (() -> Void)?

  /// Runs `body` when the work before it is done; other work waits until it returns.
  /// Not from inside another `exclusive` (it would wait for itself).
  func exclusive<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
    if isBusy {
      // handed over by `leave`, which keeps `isBusy` set
      await withCheckedContinuation { waiting.append($0) }
    } else {
      isBusy = true
    }
    defer { leave() }
    return try await body()
  }

  private func leave() {
    if waiting.isEmpty {
      isBusy = false
      onFree?()
    } else {
      waiting.removeFirst().resume()
    }
  }

  /// One call that may wait on the hardware, made off the main thread. Only inside `exclusive`.
  func offMain<T: Sendable>(_ call: @escaping @Sendable () throws -> T) async throws -> T {
    beforeCall?()
    isCalling = true
    defer { isCalling = false }
    return try await withCheckedThrowingContinuation { continuation in
      Self.queue.async { continuation.resume(with: Result { try call() }) }
    }
  }

  func offMain<T: Sendable>(_ call: @escaping @Sendable () -> T) async -> T {
    beforeCall?()
    isCalling = true
    defer { isCalling = false }
    return await withCheckedContinuation { continuation in
      Self.queue.async { continuation.resume(returning: call()) }
    }
  }
}

/// Carries an audio object to the audio queue. `AudioWork` lets one thread at a time use it.
struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
  init(_ value: Value) { self.value = value }
}
