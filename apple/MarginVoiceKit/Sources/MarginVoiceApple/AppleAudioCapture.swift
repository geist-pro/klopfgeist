import AVFoundation
import MarginVoiceCore
import MarginVoiceSession
import os

/// The audio session, the microphone, the command recognizer and the comment recorder.
///
/// It applies an `AudioPlan` and reports what the platform says. It decides nothing:
/// which microphone, whether echo cancellation is on, when a moving route is acted
/// on and how often it may toggle are `AudioPlan` and `AudioCoordinator` (core).
@MainActor
public final class AppleAudioCapture: AudioCapture {
  private nonisolated static let log = Logger.marginVoice("capture")

  struct NoInput: LocalizedError {
    var errorDescription: String? { "No microphone input is available." }
  }

  private let host: AudioEngineHost
  private let tap = MicrophoneTap()
  private let listener = CommandListener()
  private let recorder = CommentRecorder()
  /// Bumped with every tap, so events of an earlier tap (another timeline) are dropped.
  private var tapGeneration = 0
  /// The route as last read, for whoever asks while a call is out on the audio queue.
  private var lastRoute: AudioRoute?
  /// Route notifications that arrived while a call was out: reported when the engine is free.
  private var routeReasonWaiting: AudioCoordinator.RouteReason?
  private var lastOtherAudio = false
  private var recognizerLanguage: VoiceCommand.Language?
  private var recognizerError: String?
  private var observers: [NSObjectProtocol] = []

  public var onEvent: (@MainActor (CaptureEvent) -> Void)?

  public init(host: AudioEngineHost) {
    self.host = host
    host.onConfigurationChange = { [weak self] in await self?.engineConfigurationChanged() }
    host.onFree = { [weak self] in self?.reportWaitingRoute() }
    recorder.onWriteFailed = { [weak self] why in Task { @MainActor in self?.onEvent?(.recordingFailed(why)) } }
    #if os(iOS)
      observers.append(
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
          let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
          MainActor.assumeIsolated { self?.routeChanged(reason) }
        })
    #endif
  }

  // MARK: Route and permission

  /// Asked on every tick. While a call is out on the audio queue the session is not asked
  /// (the question would wait as long as the call): the last answer stands.
  public var route: AudioRoute {
    if host.isCalling, let lastRoute { return lastRoute }
    #if os(iOS)
      let route = AudioRouteMapping.route(SystemAudioSession.routeDescription)
    #else
      let t = SystemAudioSession.defaultTransports
      let route = AudioRouteMapping.macRoute(outputTransport: t.output, inputTransport: t.input)
    #endif
    lastRoute = route
    return route
  }

  public var microphonePermission: MicrophonePermission { SystemAudioSession.recordPermission }

  public func requestMicrophonePermission() async -> Bool {
    await SystemAudioSession.requestRecordPermission()
  }

  #if os(iOS)
    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
      let why: AudioCoordinator.RouteReason =
        switch reason {
        case .newDeviceAvailable: .deviceArrived
        case .oldDeviceUnavailable: .deviceLeft
        default: .other
        }
      guard !host.isCalling else {
        // a device arriving or leaving is not replaced by the changes that follow it
        if why != .other || routeReasonWaiting == nil { routeReasonWaiting = why }
        return
      }
      onEvent?(.routeChanged(route, why))
    }
  #endif

  private func reportWaitingRoute() {
    guard let why = routeReasonWaiting else { return }
    routeReasonWaiting = nil
    onEvent?(.routeChanged(route, why))
  }

  // MARK: Applying a plan

  public func apply(_ plan: AudioPlan, change: AudioPlan.Change, language: VoiceCommand.Language) async throws -> CaptureStatus {
    // One piece of work for the engine; a configuration change the pass causes (changing echo
    // cancellation does that) is the next piece, and installs the tap again.
    var status = try await host.work.exclusive {
      switch change {
      case .none, .recognizer:
        break
      case .session:
        // category options only (mixing, the headset's call microphone)
        try await host.work.offMain { try Self.configureSession(plan) }
      case .capture:
        try await rebuild(plan)
      }
      return status(for: plan)
    }
    // The recognizer never touches the engine, and starting it takes up to two seconds: outside the
    // engine's work, so Play, Pause and the beeps do not wait for it. (The session applies one plan at a time.)
    switch change {
    case .none:
      break
    case .recognizer:
      // the microphone keeps running: only the recognizer starts or stops
      if plan.recognize { await startRecognizer(language) } else { await stopRecognizer() }
    case .session:
      await matchRecognizer(to: plan, language: language)
    case .capture:
      if plan.capture, plan.recognize { await startRecognizer(language) }
    }
    status.recognizerError = plan.recognize ? recognizerError : nil
    return status
  }

  private nonisolated static func configureSession(_ plan: AudioPlan) throws {
    switch plan.session {
    case .playAndRecord:
      try SystemAudioSession.configure(useHeadsetMicrophone: plan.allowHeadsetCallMicrophone, mixWithOthers: plan.mixWithOthers)
    case .playback:
      try SystemAudioSession.configureForPlayback(mixWithOthers: plan.mixWithOthers)
    case .inactive:
      break
    }
  }

  /// Session category, the engine's input, voice processing, the tap; `apply` starts the recognizer after.
  /// Every call that can wait on the hardware is made off the main thread.
  private func rebuild(_ plan: AudioPlan) async throws {
    removeTap()
    await stopRecognizer()
    guard plan.capture else {
      // Nothing needs the microphone. Echo cancellation left on would keep the
      // book on the phone speaker when AirPods connect, so it goes too.
      if host.voiceProcessingEnabled { await host.setVoiceProcessing(false) }
      if plan.session == .playback {
        // The category change is refused while another app has the audio ("insufficient priority";
        // field trace, iPad, 2026-12: 42 times). Letting go of the microphone must not depend on it:
        // thrown from here, the input stayed attached and the session reported a failed microphone
        // and asked again on every route change. The book plays in the category that is left as well.
        await host.work.offMain {
          do {
            try Self.configureSession(plan)
          } catch {
            Self.log.notice("playback category not set while releasing the microphone: \(error.localizedDescription)")
          }
        }
        // an engine that once had the microphone would record whenever the book plays
        await host.releaseInput()
      }
      // a paused engine lets go of the microphone
      await host.stopIfIdle()
      // release the session only after the microphone has stopped: turning echo
      // cancellation off on the way activates it again
      if plan.session == .inactive { await host.work.offMain { SystemAudioSession.deactivate() } }
      return
    }
    try await host.work.offMain {
      try Self.configureSession(plan)
      try SystemAudioSession.activate()
    }
    if plan.echoCancellation != host.voiceProcessingEnabled {
      await host.setVoiceProcessing(plan.echoCancellation)
      // voice processing may have changed the session mode; restore ours so A2DP comes back
      if !plan.echoCancellation {
        await host.work.offMain { try? Self.configureSession(plan) }
      }
    }
    try await host.startEngineWithInput()
    guard installTap() else {
      Self.log.error("no microphone input (input format \(self.host.engine.inputNode.outputFormat(forBus: 0)))")
      throw NoInput()
    }
  }

  private func status(for plan: AudioPlan) -> CaptureStatus {
    CaptureStatus(
      microphone: SystemAudioSession.microphoneDescription, output: SystemAudioSession.outputDescription,
      latency: plan.capture && host.hasInput ? SystemAudioSession.latency(of: host.engine) : 0,
      recognizerError: plan.recognize ? recognizerError : nil)
  }

  // MARK: Tap

  @discardableResult
  private func installTap() -> Bool {
    tapGeneration += 1
    let generation = tapGeneration
    let listener = self.listener
    let recorder = self.recorder
    let format = tap.install(
      on: host.engine.inputNode,
      onEvent: { [weak self] event in Task { @MainActor in self?.detector(event, generation: generation) } },
      sink: { buffer, micTime in
        listener.feed(buffer, micTime: micTime)
        recorder.write(buffer)
      })
    // microphone time starts at zero with every tap
    listener.microphoneTimeRestarted()
    if format != nil { Self.log.notice("tap installed, \(self.tap.channelCount) ch") }
    return format != nil
  }

  private func removeTap() {
    tapGeneration += 1
    tap.remove()
  }

  private func detector(_ event: UtteranceDetector.Event, generation: Int) {
    guard generation == tapGeneration else { return }
    switch event {
    case .started(let time, _): onEvent?(.speech(active: true, micTime: time))
    case .ended(let time, _): onEvent?(.speech(active: false, micTime: time))
    }
  }

  /// The engine reconfigured itself (route or sample-rate change): the tap has to
  /// be installed again with the new format. The recognizer and a running comment
  /// recording carry on; both convert from whatever format arrives.
  private func engineConfigurationChanged() async {
    guard tap.isInstalled else { return }
    removeTap()
    guard installTap() else {
      onEvent?(.failed(NoInput().localizedDescription))
      return
    }
    // the new tap counts from zero: said before the start, which can take seconds with a new headset,
    // so no microphone time from the new timeline meets the old clock
    onEvent?(.restarted)
    do {
      try await host.startEngineWithInput()
      #if os(macOS)
        // The Mac has no route notification: a reconfigured engine is how AirPods
        // connecting shows. The coordinator decides again about echo cancellation.
        onEvent?(.routeChanged(route, .other))
      #endif
    } catch {
      removeTap()
      onEvent?(.failed(error.localizedDescription))
    }
  }

  public func snapshot() -> MicrophoneSnapshot {
    let s = tap.snapshot()
    return MicrophoneSnapshot(level: s.level, micTime: s.micTime, silence: s.silence, isRunning: tap.isInstalled, isBusy: host.isBusy)
  }

  // MARK: Recognizer

  private func startRecognizer(_ language: VoiceCommand.Language) async {
    guard let format = tap.format else {
      recognizerError = NoInput().localizedDescription
      return
    }
    do {
      try await listener.start(
        locale: language.locale, inputFormat: format,
        onResult: { [weak self] hypothesis, epoch in
          Task { @MainActor in
            // words timed before the microphone restarted are on a timeline that no longer exists
            guard let self, epoch == self.listener.epoch else { return }
            self.onEvent?(.hypothesis(hypothesis))
          }
        },
        // the session tries again, as after a microphone that failed to start
        onEnded: { [weak self] why in Task { @MainActor in self?.onEvent?(.failed(why)) } })
      recognizerLanguage = language
      recognizerError = nil
    } catch {
      recognizerLanguage = nil
      recognizerError = error.localizedDescription
    }
  }

  private func stopRecognizer() async {
    await listener.stop()
    recognizerLanguage = nil
    recognizerError = nil
  }

  /// After a change that left the microphone alone: the recognizer runs when the
  /// plan says so, in the plan's language.
  private func matchRecognizer(to plan: AudioPlan, language: VoiceCommand.Language) async {
    if !plan.recognize {
      if listener.isRunning { await stopRecognizer() }
    } else if !listener.isRunning || recognizerLanguage != language {
      await startRecognizer(language)
    }
  }

  // MARK: Recording

  public func startRecording(to url: URL) throws {
    guard let format = tap.format else { throw NoInput() }
    try recorder.start(url: url, inputFormat: format)
  }

  public func stopRecording() -> (duration: Double, error: String?) {
    let (duration, error) = recorder.stop()
    return (duration, error?.localizedDescription)
  }

  // MARK: Other apps

  public func isOtherAudioPlaying() -> Bool {
    // the session is not asked while a call is out on the audio queue
    if !host.isCalling { lastOtherAudio = host.otherAudio.isPlaying() }
    return lastOtherAudio
  }
}
