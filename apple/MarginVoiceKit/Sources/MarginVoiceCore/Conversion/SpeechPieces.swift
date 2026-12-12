import Foundation

/// How a neural voice is fed one utterance: in pieces of at most a few hundred characters.
///
/// Qwen3 drifts on long input (doc2audio sends it at most ~400 characters). Kokoro runs its
/// word-to-phoneme model once per word it does not know, and within one call CoreML's buffers pile up
/// until it fails: a statistics table read as one utterance stalled a Mac conversion for 30 minutes
/// (2026-11-29; 150 unknown words in one call worked, 400 did not, the same 400 in pieces did).
public enum SpeechPieces {
  /// The piece length both neural engines are fed.
  public static let maxLength = 300

  /// Splits text longer than `maxLength` at clause ends (then spaces), keeping every character.
  public static func pieces(of text: String, maxLength: Int = maxLength) -> [String] {
    var rest = Substring(text)
    var out: [String] = []
    while rest.count > maxLength {
      let window = rest.prefix(maxLength)
      // a clause end in the second half of the window, else the last space
      let half = window.index(window.startIndex, offsetBy: maxLength / 2)
      let clause = window[half...].lastIndex(where: { ";:,".contains($0) }).map { rest.index(after: $0) }
      let cut = clause ?? window.lastIndex(of: " ") ?? window.endIndex
      let piece = rest[..<cut].trimmingCharacters(in: .whitespaces)
      if !piece.isEmpty { out.append(piece) }
      rest = rest[cut...]
    }
    let last = rest.trimmingCharacters(in: .whitespaces)
    if !last.isEmpty { out.append(last) }
    return out
  }
}
