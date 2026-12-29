import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class DeviceConnectionTests: XCTestCase {
  func testUnplugAndReplugUpdatesConnectedStateAndTriggersReopen() {
    var tracker = DeviceConnectionTracker<Int>()
    XCTAssertFalse(tracker.isConnected)

    let first = tracker.deviceMatched(100)
    XCTAssertEqual(
      first,
      DeviceConnectionEvent(
        connected: true,
        becameConnected: true,
        becameDisconnected: false,
        shouldReopenListeners: true,
        shouldReleaseHeldKeys: false
      )
    )
    XCTAssertTrue(tracker.isConnected)

    XCTAssertNil(tracker.deviceMatched(100))

    let second = tracker.deviceMatched(101)
    XCTAssertEqual(
      second,
      DeviceConnectionEvent(
        connected: true,
        becameConnected: false,
        becameDisconnected: false,
        shouldReopenListeners: true,
        shouldReleaseHeldKeys: true
      )
    )

    let partialRemove = tracker.deviceRemoved(100)
    XCTAssertEqual(
      partialRemove,
      DeviceConnectionEvent(
        connected: true,
        becameConnected: false,
        becameDisconnected: false,
        shouldReopenListeners: true,
        shouldReleaseHeldKeys: true
      )
    )
    XCTAssertTrue(tracker.isConnected)

    let finalRemove = tracker.deviceRemoved(101)
    XCTAssertEqual(
      finalRemove,
      DeviceConnectionEvent(
        connected: false,
        becameConnected: false,
        becameDisconnected: true,
        shouldReopenListeners: false,
        shouldReleaseHeldKeys: true
      )
    )
    XCTAssertFalse(tracker.isConnected)
    XCTAssertNil(tracker.deviceRemoved(101))

    let replug = tracker.deviceMatched(200)
    XCTAssertEqual(
      replug,
      DeviceConnectionEvent(
        connected: true,
        becameConnected: true,
        becameDisconnected: false,
        shouldReopenListeners: true,
        shouldReleaseHeldKeys: false
      )
    )
    XCTAssertTrue(tracker.isConnected)
  }

  func testStaggeredInterfaceReleasesHeldKeys() {
    checkHeldKeyRelease { $0.deviceMatched(101) }
  }

  func testDisconnectReleasesHeldKeys() {
    checkHeldKeyRelease { $0.deviceRemoved(100) }
  }

  private func checkHeldKeyRelease(_ change: (inout DeviceConnectionTracker<Int>) -> DeviceConnectionEvent?) {
    var tracker = DeviceConnectionTracker<Int>()
    let injector = RecordingEventInjector()
    let runner = MacroRunner(injector: injector)
    let dispatcher = ActionDispatcher(injector: injector, macroRunner: runner)
    let profile = LayeredProfile(
      id: UUID(),
      name: "Default",
      layers: ["1": ["k08": Action(type: .key, keyCode: 26, modifiers: [])]]
    )

    _ = tracker.deviceMatched(100)
    dispatcher.handleAction(inputId: "k08", state: "pressed", layer: 1, profile: profile, macroLookup: [:])

    let event = change(&tracker)
    XCTAssertEqual(event?.shouldReleaseHeldKeys, true)
    if event?.shouldReleaseHeldKeys == true {
      dispatcher.releaseAll()
    }

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [], isDown: true),
      .init(usage: 26, modifiers: [], isDown: false)
    ])
  }

  func testPlanInputListenersCountsOnlyMatchedInputReadingInterfaces() {
    let device = DeviceIdentity(vendorId: 0x1532, productId: 0x0244, name: "Razer Tartarus Pro")
    let layout = DeviceLayout(name: "Test", rows: [["k01"]], labels: ["k01": "01"])
    let unmatchedMapping = DeviceMapping(
      version: 1,
      device: device,
      layout: layout,
      inputs: [
        "k01": InputDefinition(
          kind: .button,
          hid: HIDInputIdentifier(interface: 5, usagePage: 7, usage: 30, modifiers: nil)
        )
      ]
    )
    XCTAssertEqual(planInputListeners(mapping: unmatchedMapping, availableInterfaces: [0, 1, 2]), [])

    let nonKeyboardButtonMapping = DeviceMapping(
      version: 1,
      device: device,
      layout: layout,
      inputs: [
        "wheel.click": InputDefinition(
          kind: .button,
          hid: HIDInputIdentifier(interface: 1, usagePage: 9, usage: 3, modifiers: nil)
        )
      ]
    )
    XCTAssertEqual(planInputListeners(mapping: nonKeyboardButtonMapping, availableInterfaces: [0, 1, 2]), [])

    let matchedMapping = DeviceMapping(
      version: 1,
      device: device,
      layout: layout,
      inputs: [
        "k01": InputDefinition(
          kind: .button,
          hid: HIDInputIdentifier(interface: 0, usagePage: 7, usage: 30, modifiers: nil)
        ),
        "wheel.scroll": InputDefinition(
          kind: .axis,
          hid: HIDInputIdentifier(interface: 1, usagePage: 1, usage: 56, modifiers: nil)
        )
      ]
    )
    let plans = planInputListeners(mapping: matchedMapping, availableInterfaces: [0, 1, 2])
    XCTAssertEqual(plans, [
      InputListenerPlan(interface: 0, hasAxis: false, hasKeys: true),
      InputListenerPlan(interface: 1, hasAxis: true, hasKeys: false)
    ])
    XCTAssertEqual(plans.reduce(0) { $0 + $1.listenerCount }, 2)
  }
}
