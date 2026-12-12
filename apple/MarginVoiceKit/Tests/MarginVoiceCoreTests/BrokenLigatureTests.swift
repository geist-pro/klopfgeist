import Foundation
import Testing
@testable import MarginVoiceCore

/// Runs `spec/vectors/broken-ligatures.json`; the Kotlin core and doc2audio run the same file.
struct BrokenLigatureVectorTests {
  struct File: Decodable { let cases: [Case] }
  struct Case: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    let known: [String]
    let minCount: Int?
    let expected: String
    var testDescription: String { name }
  }

  static let cases = (try? SpecVectors.load("broken-ligatures", as: File.self).cases) ?? []

  @Test func theVectorFileLoads() throws {
    #expect(try SpecVectors.load("broken-ligatures", as: File.self).cases.count >= 8)
  }

  @Test(arguments: cases)
  func conformsTo(_ c: Case) {
    let known = Set(c.known.map { $0.lowercased() })
    let actual = TextCleanup.repairBrokenLigatures(c.text, minCount: c.minCount ?? 3) { known.contains($0) }
    #expect(actual == c.expected)
  }

  /// The whole document decides: one broken paragraph in a broken document is repaired, words known from
  /// elsewhere in the document count as known, and the title is repaired too.
  @Test func aDocumentIsRepairedAsAWhole() {
    let doc = SourceDocument(title: "The #ow of A!ention", blocks: [
      .heading("Signi!cant E\"ects", level: 1),
      .paragraph("Attention and flow are what we study."),
      .paragraph("a speci!c case"),
      .figure(number: "1", caption: "Di\"erent pa!erns"),
    ])
    let fixed = doc.repairingBrokenLigatures { $0 == "patterns" }
    #expect(fixed.title == "The flow of Attention")
    #expect(fixed.blocks == [
      .heading("Significant Effects", level: 1),
      .paragraph("Attention and flow are what we study."),
      .paragraph("a specific case"),
      .figure(number: "1", caption: "Different patterns"),
    ])
  }

  @Test func aCleanDocumentIsUntouched() {
    let doc = SourceDocument(title: "Hello!", blocks: [.paragraph("Wow!great \"quotes\" and #tags.")])
    #expect(doc.repairingBrokenLigatures { _ in true } == doc)
  }
}
