import Foundation

/// Where the book is, read from the player's render clock, and where a segment may start.
///
/// After the engine restarts (a route change, AirPods taking over) the player's clock can briefly
/// read a negative sample time: it has been asked to play but has not rendered yet. That is no
/// position; a negative one, kept by Pause, made the next Play schedule from frame -n and crash.
public enum PlayerClock {
  /// Media seconds now, or nil when the render clock says nothing yet (keep the last known time).
  public static func mediaTime(segmentStart: Double, sampleTime: Int64, sampleRate: Double, duration: Double) -> Double? {
    guard sampleTime >= 0, sampleRate > 0 else { return nil }
    let time = segmentStart + Double(sampleTime) / sampleRate
    guard time.isFinite else { return nil }
    return min(max(0, duration), max(0, time))
  }

  /// The frame a segment starting at `time` begins on, inside a file of `length` frames.
  public static func startFrame(time: Double, sampleRate: Double, length: Int64) -> Int64 {
    let frame = time * sampleRate
    guard frame.isFinite, frame > 0 else { return 0 }
    return min(max(0, length), Int64(frame))
  }
}
