import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class KeyRepeatTests: XCTestCase {
  private let injector = RecordingEventInjector()
  private let macroId = UUID()
  private lazy var dispatcher = ActionDispatcher(
    injector: injector,
    macroRunner: MacroRunner(injector: injector),
    keyRepeater: KeyRepeater(delay: { 0.05 }, interval: { 0.02 })
  )
  private lazy var profile = LayeredProfile(
    id: UUID(),
    name: "Default",
    layers: [
      "1": [
        "k01": Action(type: .key, keyCode: 30, modifiers: []),
        "k02": Action(type: .key, keyCode: 31, modifiers: [.leftControl]),
        "k03": Action(type: .macro, macroId: macroId),
        "k11": Action(type: .key, keyCode: 57, modifiers: []),
        "k16": Action(type: .key, keyCode: 225, modifiers: [])
      ]
    ]
  )

  private func send(_ inputId: String, _ state: String) {
    dispatcher.handleAction(inputId: inputId, state: state, layer: 1, profile: profile, macroLookup: [:])
  }

  private func wait(_ seconds: TimeInterval) {
    CFRunLoopRunInMode(.defaultMode, seconds, false)
  }

  private func repeatsDuring(_ seconds: TimeInterval) -> [RecordingEventInjector.KeyEvent] {
    let before = injector.repeatEvents.count
    wait(seconds)
    return Array(injector.repeatEvents.dropFirst(before))
  }

  func testHeldKeyRepeatsAfterDelayUntilReleased() {
    send("k01", "pressed")
    XCTAssertEqual(repeatsDuring(0.02), [])
    let repeats = repeatsDuring(0.3)
    XCTAssertGreaterThan(repeats.count, 2)
    XCTAssertEqual(Set(repeats.map(\.usage)), [30])

    send("k01", "released")
    XCTAssertEqual(repeatsDuring(0.15), [])
    XCTAssertEqual(injector.keyEvents.map(\.isDown), [true, false])
  }

  func testOnlyTheLatestKeyRepeats() {
    send("k01", "pressed")
    wait(0.15)
    send("k02", "pressed")
    let repeats = repeatsDuring(0.2)
    XCTAssertFalse(repeats.isEmpty)
    XCTAssertEqual(Set(repeats.map(\.usage)), [31])
    XCTAssertEqual(repeats.first?.modifiers, [.leftControl])

    send("k01", "released")
    XCTAssertFalse(repeatsDuring(0.15).isEmpty)

    send("k02", "released")
    XCTAssertEqual(repeatsDuring(0.15), [])
  }

  func testModifiersAndCapsLockDoNotRepeat() {
    send("k11", "pressed")
    XCTAssertEqual(repeatsDuring(0.15), [])
    send("k11", "released")

    send("k16", "pressed")
    XCTAssertEqual(repeatsDuring(0.15), [])

    send("k01", "pressed")
    XCTAssertEqual(repeatsDuring(0.15).first?.modifiers, [.leftShift])

    send("k16", "released")
    XCTAssertEqual(repeatsDuring(0.15).first?.modifiers, [])
  }

  func testMacroStopsRepeat() {
    send("k01", "pressed")
    wait(0.1)
    send("k03", "pressed")
    XCTAssertEqual(repeatsDuring(0.15), [])
  }

  func testStopAndReleaseAllEndRepeat() {
    send("k01", "pressed")
    wait(0.1)
    dispatcher.stopKeyRepeat()
    XCTAssertEqual(repeatsDuring(0.15), [])

    send("k02", "pressed")
    wait(0.1)
    dispatcher.releaseAll()
    XCTAssertEqual(repeatsDuring(0.15), [])
    XCTAssertEqual(injector.keyEvents.filter { !$0.isDown }.map(\.usage), [30, 31])
  }
}
