import AVFoundation
import os

/// What the engine host needs from the book player when the engine has to stop,
/// be replaced or reconnect. All of it is called inside the host's `work`, between calls.
@MainActor
protocol EnginePlayback: AnyObject {
  /// Whether the book is meant to play (it may be waiting for the engine).
  var isPlaying: Bool { get }
  /// The engine is about to stop: remember the position and stop the book's node.
  /// The book stays "playing"; it goes on in `engineDidChange` or when the work is done.
  func engineWillChange()
  /// The engine runs again: the book goes on if it is meant to play.
  func engineDidChange()
  /// The position is asked from the engine for the last time before a call goes out.
  func rememberTime()
  /// No work holds the engine any more: carry out what was asked meanwhile.
  func engineIsFree()
  /// Attaches the player's nodes to `engine` (first use, or a fresh engine).
  func attachNodes(to engine: AVAudioEngine)
  /// The engine was replaced: make new nodes and connect the book again.
  func engineWasReplaced()
  /// The I/O unit was replaced (voice processing): connect the book again with its format.
  func reconnectBook()
  /// The engine reconfigured itself (route or format change). `reinstall` lets the
  /// microphone side put its tap back and start the engine again.
  func engineConfigurationChanged(reinstall: () async -> Void) async
}

/// The one `AVAudioEngine` the book player and the microphone share: echo
/// cancellation (voice processing on the input node) can only take the book out
/// of the microphone signal when both run on the same engine.
///
/// Owned by `EnginePlayer` and `AppleAudioCapture`. It carries out engine
/// operations; when they happen is the session's business.
@MainActor
public final class AudioEngineHost {
  private static let log = Logger.marginVoice("engine")

  /// Replaced by `rebuild()`: an engine whose input node was touched records whenever it runs.
  public private(set) var engine = AVAudioEngine()
  public private(set) var voiceProcessingEnabled = false
  /// The microphone has been part of the engine since it was first needed; an
  /// engine with an input node records whenever it runs.
  public private(set) var hasInput = false

  weak var playback: (any EnginePlayback)?
  /// The engine reconfigured itself: input taps must be reinstalled (inside `work`).
  var onConfigurationChange: (() async -> Void)?
  /// No work holds the engine any more (after the player was told).
  var onFree: (() -> Void)?
  let otherAudio = OtherAudioMonitor()
  /// Everything that can wait on the hardware goes through here, see `AudioWork`.
  let work = AudioWork()
  private var reconfigurationWaiting = false

  /// The graph is built on first use, not at launch: creating the output unit
  /// activates the audio session implicitly, and in iOS's default category that
  /// stops whatever else is playing. The session gets a mixing category first.
  private var graphReady = false
  private var configurationObserver: NSObjectProtocol?

  public init() {
    work.beforeCall = { [weak self] in self?.playback?.rememberTime() }
    work.onFree = { [weak self] in
      self?.playback?.engineIsFree()
      self?.onFree?()
    }
  }

  /// A call is out on the audio queue: the engine and the session must not be asked now.
  var isCalling: Bool { work.isCalling }
  var isBusy: Bool { work.isBusy }

  func prepareGraph() {
    guard !graphReady else { return }
    SystemAudioSession.prepareForEngine()
    playback?.attachNodes(to: engine)
    if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    configurationObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleConfigurationChange() }
    }
    graphReady = true
  }

  var isGraphReady: Bool { graphReady }

  // Everything below runs inside `work.exclusive`.

  /// A fresh engine and nodes, the book reconnected where it was. Needed after a
  /// media services reset (the old objects are dead) and to let go of the
  /// microphone for good (an engine keeps its input node once it was touched).
  /// The book goes on when the work is done (the player starts the new engine).
  func rebuild() async {
    playback?.engineWillChange()
    let old = Unchecked(engine)
    await work.offMain { old.value.stop() }
    engine = AVAudioEngine()
    hasInput = false
    voiceProcessingEnabled = false
    graphReady = false
    playback?.engineWasReplaced()
  }

  /// The microphone is no longer needed: drop it from the engine, so playing no
  /// longer records (orange indicator, record session) and the book plays like
  /// any other audiobook. The caller has set the playback category first.
  func releaseInput() async {
    guard hasInput else { return }
    Self.log.info("releasing the microphone")
    await rebuild()
  }

  private enum VoiceProcessingResult: Sendable {
    case set, noInput
    case failed(String)
  }

  /// Enables or disables voice processing (echo cancellation). Only possible while stopped.
  func setVoiceProcessing(_ enabled: Bool) async {
    guard enabled != voiceProcessingEnabled else { return }
    let wasRunning = engine.isRunning
    playback?.engineWillChange()
    prepareGraph()
    let engine = Unchecked(engine)
    let result: VoiceProcessingResult = await work.offMain {
      if wasRunning { engine.value.stop() }
      // AVFAudio raises an Objective-C exception (uncatchable from Swift) if the
      // input has no valid format, e.g. before the record session is active.
      try? SystemAudioSession.activate()
      let input = engine.value.inputNode.inputFormat(forBus: 0)
      guard input.sampleRate > 0, input.channelCount > 0 else { return .noInput }
      do {
        try engine.value.inputNode.setVoiceProcessingEnabled(enabled)
        if enabled {
          engine.value.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        return .set
      } catch {
        return .failed(error.localizedDescription)
      }
    }
    hasInput = true
    switch result {
    case .set:
      voiceProcessingEnabled = enabled
    case .noInput:
      Self.log.error("voice processing skipped: no valid input format")
    case .failed(let why):
      Self.log.error("voice processing: \(why)")
    }
    // voice processing replaces the I/O unit; reconnect the book with its format
    if case .noInput = result {} else { playback?.reconnectBook() }
    if wasRunning { try? await startEngine() }
    playback?.engineDidChange()
  }

  /// The engine only records if its input node exists before it starts; an engine
  /// started for playback alone delivers no microphone audio (0 Hz input format).
  func startEngineWithInput() async throws {
    prepareGraph()
    if !hasInput {
      if engine.isRunning { playback?.engineWillChange() }
      let engine = Unchecked(engine)
      await work.offMain {
        if engine.value.isRunning { engine.value.stop() }
        _ = engine.value.inputNode
      }
      hasInput = true
    }
    try await startEngine()
    playback?.engineDidChange()
  }

  func startEngine() async throws {
    guard !engine.isRunning else { return }
    prepareGraph()
    let engine = Unchecked(engine)
    try await work.offMain {
      try SystemAudioSession.activate()
      engine.value.prepare()
      try engine.value.start()
    }
  }

  /// Stops the engine when nothing plays, so the microphone is released (and the
  /// orange indicator goes away) while the book is paused or closed.
  func stopIfIdle() async {
    guard playback?.isPlaying != true, engine.isRunning else { return }
    let engine = Unchecked(engine)
    await work.offMain { engine.value.stop() }
  }

  /// The engine reconfigured itself. Handled as work of its own, after whatever holds
  /// the engine now; several notifications in that time are one.
  private func handleConfigurationChange() {
    guard !reconfigurationWaiting else { return }
    reconfigurationWaiting = true
    Task {
      await work.exclusive {
        reconfigurationWaiting = false
        if let playback {
          await playback.engineConfigurationChanged { await onConfigurationChange?() }
        } else {
          await onConfigurationChange?()
        }
      }
    }
  }
}
