import Foundation

public enum VoiceCommand: String, CaseIterable, Sendable, Codable {
  /// `stop` and `pause` pause the book; `comment` starts a comment (`ReviewMachine.Settings.stopStartsComment`
  /// gives "stop" its old meaning, "pause" always pauses). `play` plays a paused book but, unlike `resume`, never ends a
  /// comment: it is an everyday word in one. `done` saves a comment and leaves the book paused.
  case stop, pause, comment, resume, play, done, cancel, back, again, mark, faster, slower, help

  public enum Language: String, CaseIterable, Sendable, Codable {
    case english = "en", german = "de"
  }

  /// Accepted phrases per language, already normalized (`TextSegmentation.normalize`).
  public static func phrases(_ language: Language) -> [VoiceCommand: [String]] {
    switch language {
    case .english:
      return [
        .stop: ["stop"],
        .pause: ["pause"],
        .comment: ["comment", "note"],
        .resume: ["continue", "go on", "resume"],
        .play: ["play"],
        .done: ["done"],
        .cancel: ["cancel", "discard", "delete that"],
        .back: ["back", "go back", "rewind"],
        .again: ["repeat", "again"],
        .mark: ["bookmark", "bookmark this", "bookmark that"],
        .faster: ["faster"],
        .slower: ["slower"],
        .help: ["help"],
      ]
    case .german:
      return [
        .stop: ["stopp", "stop", "anhalten"],
        .pause: ["pause"],
        .comment: ["kommentar", "notiz"],
        .resume: ["weiter", "weiter machen", "weitermachen", "fortsetzen"],
        .play: ["abspielen"],
        .done: ["fertig"],
        .cancel: ["abbrechen", "verwerfen", "loschen"],
        .back: ["zuruck", "zuruckspulen"],
        .again: ["nochmal", "noch mal", "wiederholen"],
        .mark: ["lesezeichen", "lesezeichen setzen"],
        .faster: ["schneller"],
        .slower: ["langsamer"],
        .help: ["hilfe"],
      ]
    }
  }

  static let fillers: Set<String> = ["please", "bitte", "okay", "ok", "uh", "um", "ah", "ahm", "ah"]

  /// Parses a standalone utterance. Only short utterances that consist of a command
  /// phrase (plus fillers like "please") count; anything longer is speech, not a command.
  public static func parse(_ utterance: String, languages: Set<Language>) -> VoiceCommand? {
    let tokens = TextSegmentation.tokens(utterance).filter { !fillers.contains($0) }
    guard !tokens.isEmpty, tokens.count <= 2 else { return nil }
    let phrase = tokens.joined(separator: " ")
    for language in Language.allCases where languages.contains(language) {
      for (command, list) in phrases(language) where list.contains(phrase) {
        return command
      }
    }
    return nil
  }

  /// What "help" says: the commands that work outside a comment, then those inside one.
  public static func help(_ language: Language, stopStartsComment: Bool = false) -> String {
    switch language {
    case .english:
      let start = stopStartsComment ? "Say stop or comment to record a comment, pause to pause" : "Say pause or stop to pause, comment to record a comment"
      return "\(start), continue to play, bookmark, back, repeat, faster or slower. "
        + "In a comment, say continue to save it and play on, done to save it and stay paused, bookmark, or cancel to discard it."
    case .german:
      let start = stopStartsComment ? "Sagen Sie Stopp oder Kommentar für einen Kommentar, Pause zum Anhalten" : "Sagen Sie Pause oder Stopp zum Anhalten, Kommentar für einen Kommentar"
      return "\(start), weiter zum Abspielen, Lesezeichen, zurück, nochmal, schneller oder langsamer. "
        + "In einem Kommentar: weiter speichert und spielt weiter, fertig speichert und hält an, Lesezeichen, oder abbrechen verwirft ihn."
    }
  }

  /// Removes the "stop" / "comment" that started the comment and was recorded at its beginning: alone, or
  /// set off by punctuation ("Stop, uh, so …"), never as the first word of a sentence ("Stop words are …").
  public static func strippingLeadingCommand(_ text: String, languages: Set<Language>) -> String {
    var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = words.first, let c = parse(first, languages: languages), c == .stop || c == .comment,
      words.count == 1 || first.last.map({ ",.;:!".contains($0) }) == true
    else { return text }
    words.removeFirst()
    return words.joined(separator: " ")
  }

  /// Removes a closing "continue" / "weiter" (or "done", "bookmark", "cancel") that ended the recording
  /// and was captured at the end of the comment.
  public static func strippingTrailingCommand(_ text: String, languages: Set<Language>) -> String {
    var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    // the recognizer writes a closing "continue" as "Continued." now and then: as a sentence of its own it is the command
    if languages.contains(.english), let lastWord = words.last, TextSegmentation.tokens(lastWord) == ["continued"],
      words.count == 1 || words[words.count - 2].last.map({ ".?!".contains($0) }) == true
    {
      words.removeLast()
    }
    // up to two closing commands ("bookmark, continue"), and the last of them as often as it was said
    // again: a command that was not taken at first is repeated until it works
    var count = 0
    var last: VoiceCommand?
    while true {
      var stripped = false
      for n in [2, 1] where words.count >= n {
        let tail = words.suffix(n).joined(separator: " ")
        if let c = parse(tail, languages: languages), CommandDetector.Context.recordingCommands.contains(c), count < 2 || c == last {
          words.removeLast(n)
          stripped = true
          last = c
          count += 1
          break
        }
      }
      if !stripped { break }
    }
    var result = words.joined(separator: " ")
    while let last = result.last, last == "," || last == ";" || last == "-" { result.removeLast() }
    return result.trimmingCharacters(in: .whitespaces)
  }
}
