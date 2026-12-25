import ApplicationServices
import GehennaCore
@testable import GehennaDaemonShared
import XCTest

private final class ModifierRecordingEventInjector: EventInjecting, @unchecked Sendable {
  struct KeyEvent: Equatable {
    let usage: Int
    let modifiers: [HIDModifier]
    let isDown: Bool
  }

  struct ScrollEvent: Equatable {
    let delta: Int
    let modifiers: [HIDModifier]
  }

  private let queue = DispatchQueue(label: "gehenna.test.modifier-injector")
  private var recordedKeys: [KeyEvent] = []
  private var recordedScrolls: [ScrollEvent] = []

  var keyEvents: [KeyEvent] {
    queue.sync { recordedKeys }
  }

  var scrollEvents: [ScrollEvent] {
    queue.sync { recordedScrolls }
  }

  func sendKey(usage: Int, modifiers: [HIDModifier]?, isDown: Bool) {
    queue.sync {
      recordedKeys.append(
        KeyEvent(usage: usage, modifiers: normalizedModifiers(modifiers), isDown: isDown)
      )
    }
  }

  func sendKeyRepeat(usage: Int, modifiers: [HIDModifier]?) {
    sendKey(usage: usage, modifiers: modifiers, isDown: true)
  }

  func sendKeyPress(usage: Int, modifiers: [HIDModifier]?) {
    sendKey(usage: usage, modifiers: modifiers, isDown: true)
    sendKey(usage: usage, modifiers: modifiers, isDown: false)
  }

  func sendScroll(delta: Int) {
    sendScroll(delta: delta, modifiers: nil)
  }

  func sendScroll(delta: Int, modifiers: [HIDModifier]?) {
    queue.sync {
      recordedScrolls.append(
        ScrollEvent(delta: delta, modifiers: normalizedModifiers(modifiers))
      )
    }
  }
}

final class HeldModifierTests: XCTestCase {
  func testCGFlagsIncludesModifierFlagOnModifierKeyDownAndClearsOnKeyUp() {
    XCTAssertEqual(cgFlags(forUsage: 225, modifiers: [], isDown: true), [.maskShift])
    XCTAssertEqual(cgFlags(forUsage: 225, modifiers: [], isDown: false), [])
    XCTAssertEqual(cgFlags(forUsage: 224, modifiers: [.leftShift], isDown: true), [.maskControl, .maskShift])
    XCTAssertEqual(cgFlags(forUsage: 224, modifiers: [.leftShift], isDown: false), [.maskShift])
    XCTAssertEqual(cgFlags(forUsage: 4, modifiers: [.leftShift], isDown: true), [.maskShift])
  }

  func testHeldModifierAppliesToOtherKeysWheelAndMacrosAndStopsOnRelease() {
    let injector = ModifierRecordingEventInjector()
    let macroQueue = DispatchQueue(label: "gehenna.test.held-modifier-macro")
    let runner = MacroRunner(injector: injector, queue: macroQueue)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let macroId = UUID()
    let macro = Macro(
      id: macroId,
      name: "TapB",
      steps: [
        MacroStep(type: .keyDown, keyCode: 5, modifiers: nil),
        MacroStep(type: .keyUp, keyCode: 5, modifiers: nil)
      ]
    )
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k12": Action(type: .key, keyCode: 4, modifiers: []),
          "k18": Action(type: .key, keyCode: 47, modifiers: [.leftControl]),
          "k01": Action(type: .macro, macroId: macroId),
          "wheel.scroll": Action(type: .scroll, scrollMultiplier: 2)
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k18", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k18", state: "released", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAxisAction(inputId: "wheel.scroll", value: 1, layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k01", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    macroQueue.sync {}
    dispatcher.handleAction(inputId: "k16", state: "released", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAxisAction(inputId: "wheel.scroll", value: 1, layer: 1, profile: profile, macroLookup: [macroId: macro])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [.leftShift], isDown: true),
      .init(usage: 4, modifiers: [.leftShift], isDown: false),
      .init(usage: 47, modifiers: [.leftControl, .leftShift], isDown: true),
      .init(usage: 47, modifiers: [.leftControl, .leftShift], isDown: false),
      .init(usage: 5, modifiers: [.leftShift], isDown: true),
      .init(usage: 5, modifiers: [.leftShift], isDown: false),
      .init(usage: 225, modifiers: [], isDown: false),
      .init(usage: 4, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [], isDown: false)
    ])
    XCTAssertEqual(injector.scrollEvents, [
      .init(delta: 2, modifiers: [.leftShift]),
      .init(delta: 2, modifiers: [])
    ])
  }

  func testMultipleHeldModifiersComposeAndReleaseIndependently() {
    let injector = ModifierRecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k17": Action(type: .key, keyCode: 224, modifiers: []),
          "k12": Action(type: .key, keyCode: 4, modifiers: [])
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k17", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k16", state: "released", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k17", state: "released", layer: 1, profile: profile, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 224, modifiers: [.leftShift], isDown: true),
      .init(usage: 4, modifiers: [.leftControl, .leftShift], isDown: true),
      .init(usage: 4, modifiers: [.leftControl, .leftShift], isDown: false),
      .init(usage: 225, modifiers: [.leftControl], isDown: false),
      .init(usage: 4, modifiers: [.leftControl], isDown: true),
      .init(usage: 4, modifiers: [.leftControl], isDown: false),
      .init(usage: 224, modifiers: [], isDown: false)
    ])
  }

  func testHeldModifierKeepsApplyingAfterProfileChangeUntilReleased() {
    let injector = ModifierRecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profileA = LayeredProfile(
      id: UUID(),
      name: "A",
      layers: [
        "1": [
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k12": Action(type: .key, keyCode: 4, modifiers: [])
        ]
      ]
    )
    let profileB = LayeredProfile(
      id: UUID(),
      name: "B",
      layers: [
        "1": [
          "k12": Action(type: .key, keyCode: 4, modifiers: [])
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profileA, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profileB, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profileB, macroLookup: [:])
    dispatcher.handleAction(inputId: "k16", state: "released", layer: 1, profile: profileB, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [.leftShift], isDown: true),
      .init(usage: 4, modifiers: [.leftShift], isDown: false),
      .init(usage: 225, modifiers: [], isDown: false)
    ])
  }

  func testHeldModifierKeepsApplyingAfterLayerChangeUntilReleased() {
    let injector = ModifierRecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Layered",
      layers: [
        "1": [
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k12": Action(type: .key, keyCode: 4, modifiers: [])
        ],
        "2": [
          "k12": Action(type: .key, keyCode: 5, modifiers: [])
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 2, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 2, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k16", state: "released", layer: 2, profile: profile, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 5, modifiers: [.leftShift], isDown: true),
      .init(usage: 5, modifiers: [.leftShift], isDown: false),
      .init(usage: 225, modifiers: [], isDown: false)
    ])
  }

  func testDisconnectAndStopReleaseHeldModifierAndNeverLeaveItStuck() {
    var tracker = DeviceConnectionTracker<Int>()
    let injector = ModifierRecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k12": Action(type: .key, keyCode: 4, modifiers: [])
        ]
      ]
    )

    _ = tracker.deviceMatched(10)
    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [:])

    let disconnect = tracker.deviceRemoved(10)
    XCTAssertEqual(disconnect?.shouldReleaseHeldKeys, true)
    if disconnect?.shouldReleaseHeldKeys == true {
      dispatcher.releaseAll()
    }

    _ = tracker.deviceMatched(20)
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [:])

    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.releaseAll()
    dispatcher.handleAction(inputId: "k12", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k12", state: "released", layer: 1, profile: profile, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 225, modifiers: [], isDown: false),
      .init(usage: 4, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [], isDown: false),
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 225, modifiers: [], isDown: false),
      .init(usage: 4, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [], isDown: false)
    ])
  }
}
