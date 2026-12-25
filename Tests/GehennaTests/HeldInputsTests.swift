import GehennaCore
import XCTest
@testable import GehennaDaemonShared

final class HeldInputsTests: XCTestCase {
  func testReleaseUsesTheActionThatWasPressed() {
    var held = HeldInputs()
    let pressed = Action(type: .key, keyCode: 4, modifiers: [.leftShift])

    XCTAssertEqual(held.action(inputId: "key.1", state: "pressed", current: pressed)?.keyCode, 4)
    XCTAssertEqual(
      held.action(inputId: "key.1", state: "released", current: Action(type: .key, keyCode: 5)),
      pressed
    )
    XCTAssertNil(held.action(inputId: "key.1", state: "released", current: pressed))
  }

  func testReleaseSurvivesAProfileThatNoLongerMapsTheKey() {
    var held = HeldInputs()
    let pressed = Action(type: .key, keyCode: 4)

    _ = held.action(inputId: "key.1", state: "pressed", current: pressed)

    XCTAssertEqual(held.action(inputId: "key.1", state: "released", current: nil), pressed)
  }

  func testReleaseOfAnUnmappedPressDoesNothing() {
    var held = HeldInputs()

    XCTAssertNil(held.action(inputId: "key.1", state: "pressed", current: nil))
    XCTAssertNil(held.action(inputId: "key.1", state: "released", current: Action(type: .key, keyCode: 4)))
  }

  func testDpadModeChangesOnlyAfterEveryDirectionIsReleased() {
    var held = HeldInputs()

    XCTAssertEqual(held.updateDpad(inputId: "dpad.up", state: "pressed", mode: .eightWay), .eightWay)
    XCTAssertEqual(held.updateDpad(inputId: "dpad.left", state: "pressed", mode: .fourWay), .eightWay)
    XCTAssertEqual(held.updateDpad(inputId: "dpad.up", state: "released", mode: .fourWay), .eightWay)
    XCTAssertEqual(held.updateDpad(inputId: "dpad.left", state: "released", mode: .fourWay), .eightWay)
    XCTAssertTrue(held.dpad.isEmpty)
    XCTAssertEqual(held.updateDpad(inputId: "dpad.up", state: "pressed", mode: .fourWay), .fourWay)
    XCTAssertEqual(held.updateDpad(inputId: "dpad.up", state: "released", mode: .eightWay), .fourWay)
  }
}
