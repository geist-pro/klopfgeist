import Testing
@testable import MarginVoiceCore

/// Field crash (iPad, 2026-11-27): AirPods took the route, the engine restarted, and the player's
/// render clock briefly read a negative sample time. The position near 0:00 went negative, Pause kept
/// it, and Play scheduled from frame -n: `AVAudioPlayerNode` raised "startFrame >= 0".
struct PlayerClockTests {
  @Test func aPlayerThatHasNotStartedRenderingHasNoPositionOfItsOwn() {
    #expect(PlayerClock.mediaTime(segmentStart: 0.4, sampleTime: -2048, sampleRate: 48_000, duration: 600) == nil)
  }

  @Test func thePositionIsTheSegmentStartPlusWhatWasPlayed() {
    #expect(PlayerClock.mediaTime(segmentStart: 10, sampleTime: 48_000, sampleRate: 48_000, duration: 600) == 11)
    #expect(PlayerClock.mediaTime(segmentStart: 599.5, sampleTime: 48_000, sampleRate: 48_000, duration: 600) == 600)
    #expect(PlayerClock.mediaTime(segmentStart: 10, sampleTime: 100, sampleRate: 0, duration: 600) == nil)
  }

  @Test func theStartFrameStaysInsideTheFile() {
    #expect(PlayerClock.startFrame(time: -0.05, sampleRate: 48_000, length: 1_000_000) == 0)
    #expect(PlayerClock.startFrame(time: .nan, sampleRate: 48_000, length: 1_000_000) == 0)
    #expect(PlayerClock.startFrame(time: 2, sampleRate: 48_000, length: 1_000_000) == 96_000)
    #expect(PlayerClock.startFrame(time: 100, sampleRate: 48_000, length: 1_000_000) == 1_000_000)
  }
}
