import Foundation
import Testing
@testable import MarginVoiceCore

/// Field test (Mac, 2026-11-29): Kokoro books were about a quarter silence. speech-swift renders each
/// chunk into a fixed 5 s window and leaves 0.7–0.9 s of it at every chunk join, so a long sentence
/// stops every 3–4 s; one short sentence came back as 5.0 s with the speech over at 3.1 s.
struct SilenceTighteningTests {
  let rate = 1000.0  // 1 kHz keeps the arrays small; the rules are in seconds

  func tone(_ seconds: Double) -> [Float] { (0..<Int(seconds * rate)).map { Float(sin(Double($0) * 0.9)) * 0.3 } }
  func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }
  func seconds(_ a: [Float]) -> Double { Double(a.count) / rate }

  @Test func aLongPauseInsideBecomesACommaPause() {
    let audio = tone(2) + silence(0.9) + tone(2)
    let out = SilenceTightening.tightened(audio, sampleRate: rate)
    #expect(abs(seconds(out) - 4.25) < 0.06, "\(seconds(out))")
  }

  @Test func shortPausesStay() {
    let audio = tone(1) + silence(0.2) + tone(1) + silence(0.3) + tone(1)
    let out = SilenceTightening.tightened(audio, sampleRate: rate)
    #expect(abs(seconds(out) - seconds(audio)) < 0.06)
  }

  @Test func leadingAndTrailingSilenceIsTrimmed() {
    let audio = silence(0.25) + tone(3) + silence(1.9)
    let out = SilenceTightening.tightened(audio, sampleRate: rate)
    #expect(abs(seconds(out) - 3.15) < 0.06, "\(seconds(out))")
  }

  @Test func silenceAloneStaysShort() {
    #expect(seconds(SilenceTightening.tightened(silence(5), sampleRate: rate)) <= 0.15)
    #expect(SilenceTightening.tightened([], sampleRate: rate).isEmpty)
  }

  @Test func quietSpeechIsNotTakenForSilence() {
    let quiet = tone(1).map { $0 * 0.1 }  // RMS ≈ 0.02
    let audio = tone(1) + quiet + tone(1)
    #expect(SilenceTightening.tightened(audio, sampleRate: rate).count == audio.count)
  }
}
