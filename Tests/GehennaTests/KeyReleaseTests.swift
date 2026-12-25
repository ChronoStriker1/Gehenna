import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class RecordingEventInjector: EventInjecting, @unchecked Sendable {
  struct KeyEvent: Equatable {
    let usage: Int
    let modifiers: [HIDModifier]
    let isDown: Bool
  }

  private let queue = DispatchQueue(label: "gehenna.test.recording-injector")
  private var recordedKeys: [KeyEvent] = []
  private var recordedScrolls: [Int] = []
  private var recordedRepeats: [KeyEvent] = []

  var keyEvents: [KeyEvent] {
    queue.sync { recordedKeys }
  }

  var scrollEvents: [Int] {
    queue.sync { recordedScrolls }
  }

  func sendKey(usage: Int, modifiers: [HIDModifier]?, isDown: Bool) {
    queue.sync {
      recordedKeys.append(
        KeyEvent(usage: usage, modifiers: normalizedModifiers(modifiers), isDown: isDown)
      )
    }
  }

  var repeatEvents: [KeyEvent] {
    queue.sync { recordedRepeats }
  }

  func sendKeyRepeat(usage: Int, modifiers: [HIDModifier]?) {
    queue.sync {
      recordedRepeats.append(
        KeyEvent(usage: usage, modifiers: normalizedModifiers(modifiers), isDown: true)
      )
    }
  }

  func sendKeyPress(usage: Int, modifiers: [HIDModifier]?) {
    sendKey(usage: usage, modifiers: modifiers, isDown: true)
    sendKey(usage: usage, modifiers: modifiers, isDown: false)
  }

  func sendScroll(delta: Int) {
    queue.sync {
      recordedScrolls.append(delta)
    }
  }
}

final class KeyReleaseTests: XCTestCase {
  func testParseArgsEnablesInjectOnReleaseByDefaultAndStillAcceptsFlag() {
    let defaultConfig = parseArgs(arguments: ["GehennaDaemon", "--enable-output"])
    XCTAssertTrue(defaultConfig.injectOnRelease)
    XCTAssertTrue(defaultConfig.enableOutput)

    let explicitConfig = parseArgs(arguments: ["GehennaDaemon", "--enable-output", "--inject-release", "--seize-fallback"])
    XCTAssertTrue(explicitConfig.injectOnRelease)
    XCTAssertTrue(explicitConfig.seizeFallback)
  }

  func testKeyPressAndReleaseSendsBothDownAndUpByDefault() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: [
        "1": [
          "k08": Action(type: .key, keyCode: 26, modifiers: []),
          "k16": Action(type: .key, keyCode: 225, modifiers: []),
          "k18": Action(type: .key, keyCode: 47, modifiers: [.leftShift])
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k08", state: "released", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k16", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k16", state: "released", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k18", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k18", state: "released", layer: 1, profile: profile, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [], isDown: true),
      .init(usage: 26, modifiers: [], isDown: false),
      .init(usage: 225, modifiers: [], isDown: true),
      .init(usage: 225, modifiers: [], isDown: false),
      .init(usage: 47, modifiers: [.leftShift], isDown: true),
      .init(usage: 47, modifiers: [.leftShift], isDown: false)
    ])
  }

  func testReleaseMatchesOriginalKeyAfterLayerAndProfileChange() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profileA = LayeredProfile(
      id: UUID(),
      name: "A",
      layers: [
        "1": ["k08": Action(type: .key, keyCode: 26, modifiers: [.leftGUI])],
        "2": ["k08": Action(type: .key, keyCode: 4, modifiers: [])]
      ]
    )
    let profileB = LayeredProfile(
      id: UUID(),
      name: "B",
      layers: [
        "1": ["k08": Action(type: .disabled)]
      ]
    )

    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 1, profile: profileA, macroLookup: [:])
    dispatcher.handleAction(inputId: "k08", state: "released", layer: 2, profile: profileB, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [.leftGUI], isDown: true),
      .init(usage: 26, modifiers: [.leftGUI], isDown: false)
    ])
  }

  func testRepressAfterBindingChangeReleasesPreviousKeyFirst() {
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Switch",
      layers: [
        "1": ["k08": Action(type: .key, keyCode: 26, modifiers: [])],
        "2": ["k08": Action(type: .key, keyCode: 4, modifiers: [])]
      ]
    )

    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 1, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 2, profile: profile, macroLookup: [:])
    dispatcher.handleAction(inputId: "k08", state: "released", layer: 2, profile: profile, macroLookup: [:])

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [], isDown: true),
      .init(usage: 26, modifiers: [], isDown: false),
      .init(usage: 4, modifiers: [], isDown: true),
      .init(usage: 4, modifiers: [], isDown: false)
    ])
  }

  func testReleaseAllReleasesHeldKeysDpadAndInFlightMacros() {
    let injector = RecordingEventInjector()
    let macroQueue = DispatchQueue(label: "gehenna.test.macro-queue")
    let runner = MacroRunner(injector: injector, queue: macroQueue)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let macroId = UUID()
    let macro = Macro(
      id: macroId,
      name: "Hold",
      steps: [
        MacroStep(type: .keyDown, keyCode: 6, modifiers: [.leftGUI]),
        MacroStep(type: .delay, delayMs: 5000),
        MacroStep(type: .keyUp, keyCode: 6, modifiers: [.leftGUI])
      ]
    )
    let profile = LayeredProfile(
      id: UUID(),
      name: "Game",
      dpadMode: .eightWay,
      layers: [
        "1": [
          "k08": Action(type: .key, keyCode: 26, modifiers: []),
          "k01": Action(type: .macro, macroId: macroId),
          "dpad.up": Action(type: .key, keyCode: 82, modifiers: []),
          "dpad.up_right": Action(type: .key, keyCode: 8, modifiers: [.leftShift])
        ]
      ]
    )

    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "dpad.up", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "dpad.right", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    dispatcher.handleAction(inputId: "k01", state: "pressed", layer: 1, profile: profile, macroLookup: [macroId: macro])
    macroQueue.sync {}

    dispatcher.releaseAll()
    macroQueue.sync {}

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [], isDown: true),
      .init(usage: 82, modifiers: [], isDown: true),
      .init(usage: 82, modifiers: [], isDown: false),
      .init(usage: 8, modifiers: [.leftShift], isDown: true),
      .init(usage: 6, modifiers: [.leftGUI], isDown: true),
      .init(usage: 8, modifiers: [.leftShift], isDown: false),
      .init(usage: 26, modifiers: [], isDown: false),
      .init(usage: 6, modifiers: [.leftGUI], isDown: false)
    ])
  }
}
