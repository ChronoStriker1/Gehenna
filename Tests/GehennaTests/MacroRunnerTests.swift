import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class MacroRunnerTests: XCTestCase {
  func testTimelineKeepsOrderAndIgnoresInvalidDelays() {
    let macro = Macro(id: UUID(), name: "Irregular", steps: [
      MacroStep(type: .keyDown, keyCode: 4, modifiers: [.leftShift]),
      MacroStep(type: .keyDown, keyCode: 5),
      MacroStep(type: .delay, delayMs: 80),
      MacroStep(type: .keyUp, keyCode: 5),
      MacroStep(type: .delay, delayMs: -500),
      MacroStep(type: .delay),
      MacroStep(type: .keyDown),
      MacroStep(type: .keyUp, keyCode: 4),
      MacroStep(type: .delay, delayMs: 120),
      MacroStep(type: .keyDown, keyCode: 6),
      MacroStep(type: .delay, delayMs: 1000)
    ])

    let timeline = MacroRunner.timeline(for: macro)

    XCTAssertEqual(timeline.map(\.offsetMs), [0, 0, 80, 80, 200])
    XCTAssertEqual(timeline.map(\.keyCode), [4, 5, 5, 4, 6])
    XCTAssertEqual(timeline.map(\.isDown), [true, true, false, false, true])
    XCTAssertEqual(timeline.map(\.modifiers), [[.leftShift], nil, nil, nil, nil])
  }

  func testTimelineOfMacroWithoutKeysIsEmpty() {
    let macro = Macro(id: UUID(), name: "Wait", steps: [MacroStep(type: .delay, delayMs: 100)])

    XCTAssertTrue(MacroRunner.timeline(for: macro).isEmpty)
  }
}
