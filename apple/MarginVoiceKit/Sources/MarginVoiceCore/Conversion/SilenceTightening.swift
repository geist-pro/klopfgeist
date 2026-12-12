import Foundation

/// Shortens the silences a neural voice leaves in its audio.
///
/// speech-swift renders Kokoro in chunks of a few seconds, each into a fixed 5 s window, and leaves
/// 0.7–0.9 s of that window at every chunk join: Kokoro books were about a quarter silence, with a
/// stop every 3–4 s inside a sentence (Mac, 2026-11-29). The narration adds its own pauses between
/// sentences, and timing is measured on the final audio, so trimming here keeps it exact.
public enum SilenceTightening {
  public struct Rules: Sendable {
    /// Below this RMS (full scale 1) a 50 ms window is silence.
    public var threshold: Float = 0.01
    /// A pause inside the audio longer than this …
    public var longestPause: Double = 0.35
    /// … becomes this long (about a comma).
    public var pause: Double = 0.25
    public var leading: Double = 0.05
    public var trailing: Double = 0.1
    public init() {}
  }

  public static func tightened(_ audio: [Float], sampleRate: Double, rules: Rules = Rules()) -> [Float] {
    let window = max(1, Int(sampleRate * 0.05))
    guard !audio.isEmpty else { return [] }
    // one flag per window: silent or not
    var quiet: [Bool] = []
    quiet.reserveCapacity(audio.count / window + 1)
    var start = 0
    while start < audio.count {
      let end = min(audio.count, start + window)
      var sum: Float = 0
      for i in start..<end { sum += audio[i] * audio[i] }
      quiet.append((sum / Float(end - start)).squareRoot() < rules.threshold)
      start = end
    }
    func samples(_ seconds: Double) -> Int { Int(seconds * sampleRate) }
    var out: [Float] = []
    out.reserveCapacity(audio.count)
    var w = 0
    while w < quiet.count {
      var e = w
      while e < quiet.count, quiet[e] == quiet[w] { e += 1 }
      let from = w * window, to = min(audio.count, e * window)
      if !quiet[w] {
        out.append(contentsOf: audio[from..<to])
      } else {
        let length = to - from
        let keep: Int
        if w == 0 && e == quiet.count {
          keep = samples(rules.leading + rules.trailing)
        } else if w == 0 {
          keep = samples(rules.leading)
        } else if e == quiet.count {
          keep = samples(rules.trailing)
        } else {
          keep = length > samples(rules.longestPause) ? samples(rules.pause) : length
        }
        // the start and end of the silence, where speech fades in and out
        let k = min(length, keep)
        out.append(contentsOf: audio[from..<(from + k / 2)])
        out.append(contentsOf: audio[(to - (k - k / 2))..<to])
      }
      w = e
    }
    return out
  }
}
