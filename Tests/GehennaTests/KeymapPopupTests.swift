import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class KeymapPopupTests: XCTestCase {
  func testKeyLabels() {
    XCTAssertEqual(HIDKeyMap.bindingName(4, modifiers: []), "A")
    XCTAssertEqual(HIDKeyMap.bindingName(44, modifiers: [.rightShift, .leftAlt]), "R-⇧ + L-⌥ + Space")
  }

  func testPopupFallsBackToLayer1LikeDaemon() {
    let macroId = UUID()
    let macro = Macro(id: macroId, name: "Quick Save", steps: [])
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "dpad.up_left": Action(type: .key, keyCode: 4, modifiers: [.leftGUI]),
          "k01": Action(type: .macro, macroId: macroId),
          "k02": Action(type: .key, keyCode: 30, modifiers: [])
        ],
        "2": [
          "k02": Action(type: .disabled)
        ]
      ]
    )

    XCTAssertEqual(
      keymapPopupActionDescription(profile: profile, layer: 2, inputId: "dpad.up_left", macrosLookup: [macroId: macro]),
      "L-⌘ + A"
    )
    XCTAssertEqual(
      keymapPopupActionDescription(profile: profile, layer: 3, inputId: "k01", macrosLookup: [macroId: macro]),
      "Quick Save"
    )
    XCTAssertEqual(
      keymapPopupActionDescription(profile: profile, layer: 2, inputId: "k02", macrosLookup: [macroId: macro]),
      "Disabled"
    )
    XCTAssertEqual(
      keymapPopupActionDescription(profile: profile, layer: 2, inputId: "k03", macrosLookup: [macroId: macro]),
      "Unassigned"
    )
  }

  func testPopupMatchesDaemonForIncompleteOrNonWheelActions() {
    let profile = LayeredProfile(
      id: UUID(),
      name: "Edge",
      layers: [
        "1": [
          "k01": Action(type: .key, keyCode: nil, modifiers: []),
          "k02": Action(type: .macro, macroId: UUID()),
          "k03": Action(type: .scroll, scrollMultiplier: 2),
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 3)
        ]
      ]
    )

    XCTAssertEqual(keymapPopupActionDescription(profile: profile, layer: 1, inputId: "k01", macrosLookup: [:]), "Unassigned")
    XCTAssertEqual(keymapPopupActionDescription(profile: profile, layer: 1, inputId: "k02", macrosLookup: [:]), "Unassigned")
    XCTAssertEqual(keymapPopupActionDescription(profile: profile, layer: 1, inputId: "k03", macrosLookup: [:]), "Unassigned")
    XCTAssertEqual(keymapPopupActionDescription(profile: profile, layer: 1, inputId: "wheel.scroll", macrosLookup: [:]), "Scroll x3")
  }
}
