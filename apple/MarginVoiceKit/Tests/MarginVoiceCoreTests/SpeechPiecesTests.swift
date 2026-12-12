import Testing
@testable import MarginVoiceCore

/// Field test (Mac, 2026-11-29): a statistics table read as one utterance stalled the conversion for
/// 30 minutes and grew to 2 GB. Kokoro runs its word-to-phoneme model once per unknown word, and
/// within one call the buffers pile up until CoreML fails ("Failed to allocate E5 buffer object"):
/// 150 unknown words worked, 400 failed; the same 400 in 300-character pieces worked.
struct SpeechPiecesTests {
  @Test func shortTextIsOnePiece() {
    #expect(SpeechPieces.pieces(of: "Short sentence.", maxLength: 300) == ["Short sentence."])
  }

  @Test func longTextBecomesPiecesWithinTheLimitKeepingEveryWord() {
    let table = (0..<400).map { "C\($0) 6.\($0 % 97) [-0.\($0 % 89), 0.\($0 % 83)]" }.joined(separator: " ")
    let pieces = SpeechPieces.pieces(of: table, maxLength: 300)
    #expect(pieces.count > 1)
    #expect(pieces.allSatisfy { $0.count <= 300 && !$0.isEmpty })
    #expect(pieces.joined(separator: " ").split(separator: " ") == table.split(separator: " "))
  }

  @Test func piecesEndAtClausesWhereThereAreSome() {
    let clause = "the participants reported that ambient feedback reduced their effort, "
    let text = String(repeating: clause, count: 10)
    let pieces = SpeechPieces.pieces(of: text, maxLength: 300)
    #expect(pieces.dropLast().allSatisfy { $0.hasSuffix(",") })
  }

  @Test func aWordLongerThanTheLimitIsCutRatherThanLost() {
    let word = String(repeating: "x", count: 700)
    let pieces = SpeechPieces.pieces(of: word, maxLength: 300)
    #expect(pieces.joined() == word)
    #expect(pieces.allSatisfy { $0.count <= 300 })
  }
}
