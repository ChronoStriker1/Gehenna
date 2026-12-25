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
        shouldReleaseHeldKeys: false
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

  func testDisconnectReleasesHeldKeys() {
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

    let disconnect = tracker.deviceRemoved(100)
    XCTAssertEqual(disconnect?.shouldReleaseHeldKeys, true)
    XCTAssertFalse(tracker.isConnected)
    if disconnect?.shouldReleaseHeldKeys == true {
      dispatcher.releaseAll()
    }

    XCTAssertEqual(injector.keyEvents, [
      .init(usage: 26, modifiers: [], isDown: true),
      .init(usage: 26, modifiers: [], isDown: false)
    ])
  }
}
