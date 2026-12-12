import AVFoundation

/// A comment's recording is AAC in an .m4a, which can only be read once it is finished. Next to it the recorder
/// keeps a journal: the same audio as plain PCM in a CAF file, which stays readable when the app is killed or
/// crashes mid-comment. A finished recording deletes its journal; one left over is turned into the .m4a.
public enum RecordingRecovery {
  public static func journalURL(for recording: URL) -> URL {
    recording.appendingPathExtension("journal.caf")
  }

  /// The recording's length in seconds: read from the .m4a if it was finished, otherwise rebuilt from its
  /// journal (which is then deleted). Nil when neither holds audio.
  public static func recover(_ recording: URL) throws -> Double? {
    let journal = journalURL(for: recording)
    if let finished = duration(of: recording), finished > 0 {
      try? FileManager.default.removeItem(at: journal)
      return finished
    }
    guard FileManager.default.fileExists(atPath: journal.path) else { return nil }
    let input = try AVAudioFile(forReading: journal)
    guard input.length > 0 else {
      try? FileManager.default.removeItem(at: journal)
      return nil
    }
    try? FileManager.default.removeItem(at: recording)
    let format = input.processingFormat
    do {
      let output = try AVAudioFile(forWriting: recording, settings: CommentRecorder.settings(sampleRate: format.sampleRate),
        commonFormat: format.commonFormat, interleaved: format.isInterleaved)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { return nil }
      while input.framePosition < input.length {
        try input.read(into: buffer)
        if buffer.frameLength == 0 { break }
        try output.write(from: buffer)
      }
    }
    try? FileManager.default.removeItem(at: journal)
    return duration(of: recording)
  }

  static func duration(of url: URL) -> Double? {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
    return Double(file.length) / file.fileFormat.sampleRate
  }
}
