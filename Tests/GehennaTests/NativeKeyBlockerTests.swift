import XCTest
@testable import GehennaHID

private final class FakeKeyboard: NativeKeyboardService {
  let identifier: UInt64
  var mapping: [KeyUsageMapping]
  var acceptsChanges = true

  init(identifier: UInt64, mapping: [KeyUsageMapping] = []) {
    self.identifier = identifier
    self.mapping = mapping
  }

  func keyMapping() -> [KeyUsageMapping] {
    mapping
  }

  func setKeyMapping(_ mapping: [KeyUsageMapping]) -> Bool {
    guard acceptsChanges else {
      return false
    }
    self.mapping = mapping
    return true
  }
}

final class NativeKeyBlockerTests: XCTestCase {
  private let capsToEscape = [KeyUsageMapping(source: 0x7_0000_0039, destination: 0x7_0000_0029)]

  func testBlockedMappingCoversEveryKeyAndModifier() {
    let sources = NativeKeyBlocker.blockedMapping.map(\.source)

    XCTAssertEqual(sources.count, 228)
    XCTAssertEqual(sources.first, 30_064_771_076)
    XCTAssertEqual(sources.last, 30_064_771_303)
    XCTAssertEqual(Set(NativeKeyBlocker.blockedMapping.map(\.destination)), [30_064_771_072])
  }

  func testStopRestoresPreviousMappings() {
    let keypad = FakeKeyboard(identifier: 1, mapping: capsToEscape)
    let dpad = FakeKeyboard(identifier: 2)
    let blocker = NativeKeyBlocker(keyboards: { [keypad, dpad] })

    XCTAssertTrue(blocker.block())
    XCTAssertTrue(blocker.block())
    XCTAssertEqual(keypad.mapping, NativeKeyBlocker.blockedMapping)
    XCTAssertEqual(dpad.mapping, NativeKeyBlocker.blockedMapping)

    blocker.stop()

    XCTAssertEqual(keypad.mapping, capsToEscape)
    XCTAssertEqual(dpad.mapping, [])
  }

  func testBlockAfterStopChangesNothing() {
    let keypad = FakeKeyboard(identifier: 1)
    let blocker = NativeKeyBlocker(keyboards: { [keypad] })

    blocker.stop()

    XCTAssertFalse(blocker.block())
    XCTAssertEqual(keypad.mapping, [])
  }

  func testUnblockClearsMappingLeftByKilledDaemon() {
    let keypad = FakeKeyboard(identifier: 1, mapping: NativeKeyBlocker.blockedMapping)
    let remapped = FakeKeyboard(identifier: 2, mapping: capsToEscape)
    let blocker = NativeKeyBlocker(keyboards: { [keypad, remapped] })

    blocker.unblock()

    XCTAssertEqual(keypad.mapping, [])
    XCTAssertEqual(remapped.mapping, capsToEscape)
  }

  func testStopClearsMappingLeftByKilledDaemon() {
    let keypad = FakeKeyboard(identifier: 1, mapping: NativeKeyBlocker.blockedMapping)
    let blocker = NativeKeyBlocker(keyboards: { [keypad] })

    XCTAssertTrue(blocker.block())
    blocker.stop()

    XCTAssertEqual(keypad.mapping, [])
  }

  func testPartialFailureLeavesNoKeyboardBlocked() {
    let keypad = FakeKeyboard(identifier: 1, mapping: capsToEscape)
    let dpad = FakeKeyboard(identifier: 2)
    dpad.acceptsChanges = false
    let blocker = NativeKeyBlocker(keyboards: { [keypad, dpad] })

    XCTAssertFalse(blocker.block())
    XCTAssertEqual(keypad.mapping, capsToEscape)

    dpad.acceptsChanges = true
    XCTAssertTrue(blocker.block())
  }

  func testBlocksKeyboardsThatAppearLater() {
    var keyboards: [FakeKeyboard] = []
    let blocker = NativeKeyBlocker(keyboards: { keyboards })
    XCTAssertFalse(blocker.block())

    let first = FakeKeyboard(identifier: 1)
    keyboards = [first]
    XCTAssertTrue(blocker.block())

    let replugged = FakeKeyboard(identifier: 2, mapping: capsToEscape)
    keyboards = [replugged]
    XCTAssertTrue(blocker.block())
    XCTAssertEqual(replugged.mapping, NativeKeyBlocker.blockedMapping)

    blocker.stop()
    XCTAssertEqual(replugged.mapping, capsToEscape)
  }
}
