import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class WheelInputTests: XCTestCase {
  func testShippedMappingResolvesTartarusProWheelPress() throws {
    let configURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("configs/tartarus-pro.windows-default.json")
    let mapping = try JSONDecoder().decode(DeviceMapping.self, from: Data(contentsOf: configURL))
    let wheelPress = InputKey(interface: 1, usagePage: 9, usage: 3, modifiers: [])

    XCTAssertEqual(buildLookup(mapping: mapping)[wheelPress], "wheel.click")
  }

  func testWheelClickDoesNotTriggerWheelUpBinding() {
    let injector = RecordingEventInjector()
    let macroQueue = DispatchQueue(label: "gehenna.test.wheel-macro")
    let runner = MacroRunner(injector: injector, queue: macroQueue)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let clickMacroId = UUID()
    let clickMacro = Macro(
      id: clickMacroId,
      name: "Wheel Click Macro",
      steps: [
        MacroStep(type: .keyDown, keyCode: 40, modifiers: nil),
        MacroStep(type: .keyUp, keyCode: 40, modifiers: nil)
      ]
    )
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "wheel.up": Action(type: .key, keyCode: 82, modifiers: []),
          "wheel.down": Action(type: .key, keyCode: 81, modifiers: []),
          "wheel.click": Action(type: .macro, macroId: clickMacroId),
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 2)
        ]
      ]
    )

    dispatcher.handleAxisAction(
      inputId: "wheel.click",
      value: 1,
      layer: 1,
      profile: profile,
      macroLookup: [clickMacroId: clickMacro]
    )
    macroQueue.sync {}

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 40, modifiers: [], isDown: true),
      .init(usage: 40, modifiers: [], isDown: false)
    ])
  }

  func testWheelClickButtonValuePressesAndReleasesOwnBinding() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "wheel.up": Action(type: .key, keyCode: 82, modifiers: []),
          "wheel.click": Action(type: .key, keyCode: 44, modifiers: [])
        ]
      ]
    )

    XCTAssertNil(
      dispatcher.handleValueInput(
        inputId: "wheel.click",
        kind: .button,
        value: 0,
        layer: 1,
        profile: profile,
        macroLookup: [:]
      )
    )
    XCTAssertEqual(
      dispatcher.handleValueInput(
        inputId: "wheel.click",
        kind: .button,
        value: 1,
        layer: 1,
        profile: profile,
        macroLookup: [:]
      ),
      "pressed"
    )
    XCTAssertEqual(
      dispatcher.handleValueInput(
        inputId: "wheel.click",
        kind: .button,
        value: 0,
        layer: 1,
        profile: profile,
        macroLookup: [:]
      ),
      "released"
    )

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 44, modifiers: [], isDown: true),
      .init(usage: 44, modifiers: [], isDown: false)
    ])
  }

  func testWheelScrollStillUsesWheelUpDownAndFallsBackToScroll() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let boundProfile = LayeredProfile(
      id: UUID(),
      name: "Bound",
      layers: [
        "1": [
          "wheel.up": Action(type: .key, keyCode: 82, modifiers: []),
          "wheel.down": Action(type: .key, keyCode: 81, modifiers: []),
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 3)
        ]
      ]
    )
    let fallbackProfile = LayeredProfile(
      id: UUID(),
      name: "Fallback",
      layers: [
        "1": [
          "wheel.up": Action(type: .disabled),
          "wheel.down": Action(type: .disabled),
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 3)
        ]
      ]
    )

    XCTAssertEqual(
      dispatcher.handleValueInput(
        inputId: "wheel.scroll",
        kind: .axis,
        value: 1,
        layer: 1,
        profile: boundProfile,
        macroLookup: [:]
      ),
      "axis"
    )
    XCTAssertEqual(
      dispatcher.handleValueInput(
        inputId: "wheel.scroll",
        kind: .axis,
        value: -1,
        layer: 1,
        profile: boundProfile,
        macroLookup: [:]
      ),
      "axis"
    )
    XCTAssertEqual(
      dispatcher.handleValueInput(
        inputId: "wheel.scroll",
        kind: .axis,
        value: 2,
        layer: 1,
        profile: fallbackProfile,
        macroLookup: [:]
      ),
      "axis"
    )

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 82, modifiers: [], isDown: true),
      .init(usage: 82, modifiers: [], isDown: false),
      .init(usage: 81, modifiers: [], isDown: true),
      .init(usage: 81, modifiers: [], isDown: false)
    ])
    XCTAssertEqual(injector.scrollEvents, [6])
  }

  func testPlainScrollIsLeftToTheWheelWhenItScrollsNatively() {
    let injector = RecordingEventInjector()
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: MacroRunner(injector: injector))
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": ["wheel.scroll": Action(type: .scroll, scrollMultiplier: 1)],
        "2": ["wheel.scroll": Action(type: .scroll, scrollMultiplier: 3)],
        "3": ["wheel.up": Action(type: .key, keyCode: 82, modifiers: [])]
      ]
    )

    func turnWheel(layer: Int, scrollsNatively: Bool) {
      XCTAssertEqual(
        dispatcher.handleValueInput(
          inputId: "wheel.scroll",
          kind: .axis,
          value: 1,
          layer: layer,
          profile: profile,
          macroLookup: [:],
          scrollsNatively: scrollsNatively
        ),
        "axis"
      )
    }

    turnWheel(layer: 1, scrollsNatively: true)
    XCTAssertEqual(injector.scrollEvents, [])

    turnWheel(layer: 1, scrollsNatively: false)
    XCTAssertEqual(injector.scrollEvents, [1])

    turnWheel(layer: 2, scrollsNatively: true)
    XCTAssertEqual(injector.scrollEvents, [1, 3])

    turnWheel(layer: 3, scrollsNatively: true)
    XCTAssertEqual(injector.keyEvents.map(\.usage), [82, 82])
  }

  func testWheelUseDuringLayerHoldMarksHoldUsedAndPreventsLayerToggle() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "2": [
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 1),
          "wheel.click": Action(type: .key, keyCode: 44, modifiers: [])
        ]
      ]
    )

    var layerState = LayerHoldState()
    layerState.beginHold()
    XCTAssertEqual(layerState.effectiveLayer, 2)
    if let scrollState = dispatcher.handleValueInput(
      inputId: "wheel.scroll",
      kind: .axis,
      value: 1,
      layer: layerState.effectiveLayer,
      profile: profile,
      macroLookup: [:]
    ) {
      layerState.recordInput(state: scrollState)
    }
    let afterScroll = layerState.endHold()
    XCTAssertFalse(afterScroll.toggled)
    XCTAssertEqual(layerState.currentLayer, 1)

    layerState.beginHold()
    if let clickState = dispatcher.handleValueInput(
      inputId: "wheel.click",
      kind: .button,
      value: 1,
      layer: layerState.effectiveLayer,
      profile: profile,
      macroLookup: [:]
    ) {
      layerState.recordInput(state: clickState)
    }
    let afterClick = layerState.endHold()
    XCTAssertFalse(afterClick.toggled)
    XCTAssertEqual(layerState.currentLayer, 1)

    layerState.beginHold()
    let afterTapOnly = layerState.endHold()
    XCTAssertTrue(afterTapOnly.toggled)
    XCTAssertEqual(layerState.currentLayer, 2)
  }
}
