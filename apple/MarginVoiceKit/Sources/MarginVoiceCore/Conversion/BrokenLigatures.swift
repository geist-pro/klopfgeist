import Foundation

/// Broken ligatures. A PDF font that lost its ToUnicode map gives its ligature glyphs as the ASCII codes of
/// their slots: in ACM's Libertine fi and tt → "!", ff → `"`, fl → "#", ffi → "$", ffl → "%" ("signi!cantly",
/// "e"ects", "#ow", "di$culty"; Mac runs, 2026-11-29). Same rule as doc2audio's `cleanup.py`; the cases are
/// in `spec/vectors/broken-ligatures.json`.
extension TextCleanup {
  static let ligatureGuesses: [Character: [String]] = ["!": ["fi", "tt"], "\"": ["ff"], "#": ["fl"], "$": ["ffi", "ffl"], "%": ["ffl"]]
  /// A letter before and a lowercase letter after, or "!"/"#" at a word start.
  static let brokenLigatureSlot = try! NSRegularExpression(pattern: ##"(?<=[A-Za-zÄÖÜäöüß])[!"#$%](?=[a-zäöüß])|(?<![\w"'!#$%])[!#](?=[a-zäöüß])"##)
  static let brokenLigatureWord = try! NSRegularExpression(pattern: ##"[A-Za-zÄÖÜäöüß!"#$%]*[A-Za-zÄÖÜäöüß][A-Za-zÄÖÜäöüß!"#$%]*"##)
  static let cleanWord = try! NSRegularExpression(pattern: ##"(?<![!"#$%\w])[A-Za-zÄÖÜäöüß]{3,}(?![!"#$%\w])"##)
  /// Fewer slots than this in a text: real punctuation, not a broken font.
  public static let minBrokenLigatures = 3

  public static func countBrokenLigatures(_ s: String) -> Int {
    brokenLigatureSlot.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
  }

  /// "signi!cant" → "significant" when `text` has at least `minCount` slots. `isKnown` gets lowercase words.
  public static func repairBrokenLigatures(_ text: String, minCount: Int = minBrokenLigatures, isKnown: (String) -> Bool) -> String {
    guard countBrokenLigatures(text) >= minCount else { return text }
    let ns = text as NSString
    var out = ""
    var last = 0
    for m in brokenLigatureWord.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      out += repairWord(ns.substring(with: m.range), isKnown: isKnown)
      last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
  }

  /// The first guess that gives a known word; else the first guess, unless the word starts with its slot.
  static func repairWord(_ word: String, isKnown: (String) -> Bool) -> String {
    let ns = word as NSString
    let slots = brokenLigatureSlot.matches(in: word, range: NSRange(location: 0, length: ns.length)).map { $0.range.location }
    guard let firstSlot = slots.first else { return word }
    var choices: [[String]] = [[]]
    for i in slots {
      let guesses = ligatureGuesses[Character(ns.substring(with: NSRange(location: i, length: 1)))] ?? []
      choices = choices.flatMap { c in guesses.map { c + [$0] } }
    }
    let candidates = choices.map { choice -> String in
      var s = ""
      var last = 0
      for (i, ligature) in zip(slots, choice) {
        s += ns.substring(with: NSRange(location: last, length: i - last)) + ligature
        last = i + 1
      }
      return s + ns.substring(from: last)
    }
    if let known = candidates.first(where: { isKnownWord($0, isKnown) }) { return known }
    return firstSlot > 0 ? candidates[0] : word
  }

  /// The word, its plural, or its stem without s/es/ed/d/ing/ly is known.
  static func isKnownWord(_ word: String, _ isKnown: (String) -> Bool) -> Bool {
    let w = word.trimmingCharacters(in: CharacterSet(charactersIn: "!\"#$%")).lowercased()
    var forms = [w, w + "s", w + "es"]
    for suffix in ["s", "es", "ed", "d", "ing", "ly"] where w.hasSuffix(suffix) && w.count - suffix.count >= 3 {
      forms.append(String(w.dropLast(suffix.count)))
    }
    return forms.contains(where: isKnown)
  }

  /// Lowercase words of 3+ letters that touch no slot character: the document's own vocabulary.
  public static func cleanWords(_ s: String) -> Set<String> {
    let ns = s as NSString
    return Set(cleanWord.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range).lowercased() })
  }
}

extension SourceDocument {
  /// A broken font garbles every fi/ff/fl of a document the same way, so the whole text decides, and words
  /// found intact elsewhere in the document count as known, besides `isKnown` (e.g. a spell checker).
  public func repairingBrokenLigatures(isKnown extra: (String) -> Bool) -> SourceDocument {
    let text = plainText
    guard TextCleanup.countBrokenLigatures(text) >= TextCleanup.minBrokenLigatures else { return self }
    let own = TextCleanup.cleanWords(text)
    func fix(_ s: String) -> String { TextCleanup.repairBrokenLigatures(s, minCount: 1) { own.contains($0) || extra($0) } }
    return SourceDocument(title: title.map(fix), blocks: blocks.map { b in
      switch b {
      case .heading(let t, let level): .heading(fix(t), level: level)
      case .paragraph(let t): .paragraph(fix(t))
      case .listItem(let t): .listItem(fix(t))
      case .figure(let n, let c): .figure(number: n, caption: fix(c))
      case .table(let n, let c): .table(number: n, caption: fix(c))
      case .equation: b
      }
    })
  }
}
