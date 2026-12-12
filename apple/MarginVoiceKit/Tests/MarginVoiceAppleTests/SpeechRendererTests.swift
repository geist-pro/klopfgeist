import AVFAudio
import Foundation
import MarginVoiceApple
import MarginVoiceCore
import Testing

struct SpeechRendererTests {
  @Test func rendersWithExactTiming() async throws {
    let doc = SourceDocument(title: "A Short Test", blocks: [
      .heading("Introduction", level: 1),
      .paragraph("This is the first sentence. Here is a second one, e.g. with an abbreviation."),
      .heading("Results", level: 1),
      .paragraph("The effect was large (p < .001). We are done."),
    ])
    let plan = Narrator.plan(doc, language: "en")
    let voice = try #require(SpeechRenderer.bestVoice(language: "en"))
    print("voice:", voice.name, voice.quality.rawValue)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-test.m4a")
    let out = try await SpeechRenderer(voice: voice).render(plan, to: url)
    print("duration", out.duration, "chunks", out.timing.chunks.count, "chapters", out.chapters.map(\.title))
    #expect(out.timing.chunks.count == plan.utterances.count)
    #expect(out.chapters.map(\.title) == ["A Short Test", "Introduction", "Results"])
    let file = try AVAudioFile(forReading: url)
    let fileDuration = Double(file.length) / file.processingFormat.sampleRate
    #expect(abs(fileDuration - out.duration) < 0.2)
    // the sidecar maps back onto the narration text exactly
    let text = NarrationText(plan.text)
    let map = TimeTextMap.fromSidecar(out.timing.convertedToCharacterOffsets(in: text), textLength: text.count, duration: out.duration)
    let results = try #require(plan.utterances.first { $0.text.hasPrefix("The effect") })
    let chunk = try #require(out.timing.chunks.first { abs($0.start - map.time(at: results.range.lowerBound)) < 0.01 })
    #expect(chunk.end > chunk.start)
    print(plan.text)
  }

  /// A neural voice hands back samples per sentence: each sentence's chunk lasts
  /// exactly as long as its samples, pauses go between, and the file matches.
  @Test func rendersSampleVoiceWithExactTiming() async throws {
    let doc = SourceDocument(title: "Neural", blocks: [
      .heading("Introduction", level: 1),
      .paragraph("One short sentence. And a second, somewhat longer sentence follows here."),
    ])
    let plan = Narrator.plan(doc, language: "en")
    // 10 ms of a quiet tone per character, at Kokoro's rate
    let voice = SpeechRenderer.SampleVoice(name: "Tone", sampleRate: 24000) { text in
      (0..<(text.count * 240)).map { Float(sin(Double($0) * 0.05) * 0.1) }
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-sample-test.m4a")
    let renderer = SpeechRenderer(sampleVoice: voice)
    #expect(renderer.voiceName == "Tone")
    let out = try await renderer.render(plan, to: url)
    #expect(out.timing.chunks.count == plan.utterances.count)
    for (chunk, utterance) in zip(out.timing.chunks, plan.utterances) {
      #expect(abs((chunk.end - chunk.start) - Double(utterance.text.count) * 0.01) < 0.001)
    }
    let pauses = plan.utterances.dropLast().map(\.pauseAfter).reduce(0, +)
    let spoken = plan.utterances.map { Double($0.text.count) * 0.01 }.reduce(0, +)
    #expect(abs(out.duration - (spoken + pauses + (plan.utterances.last?.pauseAfter ?? 0))) < 0.01)
    let file = try AVAudioFile(forReading: url)
    #expect(abs(Double(file.length) / file.processingFormat.sampleRate - out.duration) < 0.2)
  }

  @Test func sampleVoiceCancels() async throws {
    let plan = Narrator.plan(SourceDocument(title: "T", blocks: [.paragraph("A. B. C. D.")]), language: "en")
    let voice = SpeechRenderer.SampleVoice(name: "Slow", sampleRate: 24000) { _ in
      try await Task.sleep(for: .seconds(5))
      return [0]
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-cancel-test.m4a")
    let task = Task { try await SpeechRenderer(sampleVoice: voice).render(plan, to: url) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
  }
}
