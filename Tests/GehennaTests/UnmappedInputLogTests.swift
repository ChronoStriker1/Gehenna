@testable import GehennaDaemonShared
@testable import GehennaHID
import XCTest

final class UnmappedInputLogTests: XCTestCase {
  func testUnmappedButtonValueLogLineFormatsPressAndRelease() {
    let press = HIDValueEvent(
      usagePage: 9,
      usage: 3,
      intValue: 1,
      logicalMin: 0,
      logicalMax: 1,
      elementType: "Input_Button",
      cookie: 1
    )
    let release = HIDValueEvent(
      usagePage: 9,
      usage: 3,
      intValue: 0,
      logicalMin: 0,
      logicalMax: 1,
      elementType: "Input_Button",
      cookie: 1
    )

    XCTAssertEqual(
      unmappedValueLogLine(interface: 1, event: press),
      "[unmapped] interface=1 page=9 usage=3 value=1"
    )
    XCTAssertEqual(
      unmappedValueLogLine(interface: 1, event: release),
      "[unmapped] interface=1 page=9 usage=3 value=0"
    )
  }

  func testUnmappedAxisValueLogLineReturnsNil() {
    let axis = HIDValueEvent(
      usagePage: 1,
      usage: 56,
      intValue: 1,
      logicalMin: -127,
      logicalMax: 127,
      elementType: "Input_Axis",
      cookie: 2
    )

    XCTAssertNil(unmappedValueLogLine(interface: 1, event: axis))
  }
}
