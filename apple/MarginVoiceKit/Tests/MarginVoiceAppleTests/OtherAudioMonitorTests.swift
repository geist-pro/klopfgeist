#if os(macOS)
  import Foundation
  import Testing

  @testable import MarginVoiceApple

  /// On the Mac, the system's speech service runs audio output while our own
  /// recognizer listens. Counted as "another app playing", it made Klopfgeist stop
  /// listening two seconds after it started, then start again: the microphone
  /// indicator and the toolbar flickered.
  @Suite struct OtherAudioMonitorTests {
    @Test func theSpeechServiceIsNotAnotherApp() {
      #expect(!OtherAudioMonitor.counts(executable: "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd"))
    }

    @Test func appsAndBrowserHelpersCount() {
      #expect(OtherAudioMonitor.counts(executable: "/System/Applications/Music.app/Contents/MacOS/Music"))
      #expect(
        OtherAudioMonitor.counts(
          executable: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"))
      // a process we can't look at still counts
      #expect(OtherAudioMonitor.counts(executable: nil))
    }

    @Test func readsTheExecutableOfARunningProcess() {
      #expect(OtherAudioMonitor.executablePath(ProcessInfo.processInfo.processIdentifier) != nil)
    }
  }
#endif
