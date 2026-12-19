import Foundation
import Testing

@testable import MarginVoiceApple

/// The rule behind the AirPods freeze (iPad, 2026-12-12): a call that waits on the audio
/// hardware never runs on the main thread, and the main actor stays free while it waits.
@MainActor
struct AudioWorkTests {
  @Test func aCallRunsOffTheMainThreadAndTheMainActorStaysFree() async {
    let work = AudioWork()
    let release = DispatchSemaphore(value: 0)
    var servedMeanwhile = false

    let job = Task {
      await work.exclusive {
        await work.offMain {
          #expect(!Thread.isMainThread)
          // the hardware takes its time
          release.wait()
        }
      }
    }
    // a tap arrives while the call is out
    while !work.isCalling { await Task.yield() }
    #expect(work.isBusy)
    servedMeanwhile = true
    release.signal()
    await job.value

    #expect(servedMeanwhile)
    #expect(!work.isBusy)
    #expect(!work.isCalling)
  }

  @Test func workRunsOneAtATimeInTheOrderAsked() async {
    let work = AudioWork()
    var order: [String] = []
    var freed = 0
    work.onFree = { freed += 1 }

    let first = Task {
      await work.exclusive {
        order.append("first begins")
        await work.offMain { Thread.sleep(forTimeInterval: 0.05) }
        order.append("first ends")
      }
    }
    while !work.isBusy { await Task.yield() }
    let second = Task { await work.exclusive { order.append("second") } }
    let third = Task { await work.exclusive { order.append("third") } }
    await first.value
    await second.value
    await third.value

    #expect(order == ["first begins", "first ends", "second", "third"])
    // told once, when nothing was waiting any more
    #expect(freed == 1)
    #expect(!work.isBusy)
  }

  @Test func theEngineIsAskedOnceMoreBeforeACallGoesOut() async {
    let work = AudioWork()
    var asked: [Bool] = []
    work.beforeCall = { asked.append(work.isCalling) }
    await work.exclusive {
      await work.offMain {}
      await work.offMain {}
    }
    #expect(asked == [false, false])
  }

  @Test func aCallThatThrowsLeavesTheWorkFree() async {
    struct Refused: Error {}
    let work = AudioWork()
    await #expect(throws: Refused.self) {
      try await work.exclusive {
        try await work.offMain { throw Refused() }
      }
    }
    #expect(!work.isBusy)
    #expect(!work.isCalling)
  }
}
