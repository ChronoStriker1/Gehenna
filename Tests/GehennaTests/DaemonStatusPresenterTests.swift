@testable import GehennaDaemonShared
import XCTest

final class DaemonStatusPresenterTests: XCTestCase {
  func testRefreshKeepsFailureAndPermissionMessagesUntilStateChangesOrForced() {
    var presenter = DaemonStatusPresenter()
    XCTAssertEqual(presenter.refresh(isRunning: false, pid: 0), "Stopped")

    presenter.setMessage(
      "Grant Input Monitoring + Accessibility for Gehenna, then start daemon again.",
      forRunningState: false
    )
    XCTAssertEqual(
      presenter.refresh(isRunning: false, pid: 0),
      "Grant Input Monitoring + Accessibility for Gehenna, then start daemon again."
    )
    XCTAssertEqual(
      presenter.refresh(isRunning: true, pid: 4321),
      "Running (pid 4321)"
    )

    presenter.setMessage("Failed to start daemon in non-seized mode (exit 2).", forRunningState: false)
    XCTAssertEqual(
      presenter.refresh(isRunning: false, pid: 0),
      "Failed to start daemon in non-seized mode (exit 2)."
    )
    XCTAssertEqual(
      presenter.refresh(isRunning: false, pid: 0, force: true),
      "Stopped"
    )
  }

  func testStopSignalMessageUpdatesToStoppedOnceDaemonStops() {
    var presenter = DaemonStatusPresenter()
    XCTAssertEqual(presenter.refresh(isRunning: true, pid: 900), "Running (pid 900)")

    presenter.setMessage("Stop signal sent.")
    XCTAssertEqual(presenter.refresh(isRunning: true, pid: 900), "Stop signal sent.")
    XCTAssertEqual(presenter.refresh(isRunning: false, pid: 0), "Stopped")
  }

  func testBriefMessagesExpireButFailuresStay() {
    var presenter = DaemonStatusPresenter()
    let start = Date(timeIntervalSince1970: 1000)
    XCTAssertEqual(presenter.refresh(isRunning: true, pid: 7, now: start), "Running (pid 7)")

    presenter.setMessage("Log copied to clipboard.", now: start)
    XCTAssertEqual(presenter.refresh(isRunning: true, pid: 7, now: start.addingTimeInterval(9)), "Log copied to clipboard.")
    XCTAssertEqual(presenter.refresh(isRunning: true, pid: 7, now: start.addingTimeInterval(10)), "Running (pid 7)")

    presenter.setMessage("Failed to start daemon.", forRunningState: false, now: start)
    XCTAssertEqual(presenter.refresh(isRunning: false, pid: 0, now: start.addingTimeInterval(3600)), "Failed to start daemon.")
  }

  func testNewClientImmediatelyReceivesLatestStatus() throws {
    var pair: [Int32] = [-1, -1]
    try XCTSkipUnless(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    let publisher = StatusPublisher()
    for layer in [1, 3] {
      publisher.publish(DaemonStatus(
        pid: 123, deviceName: "Razer Tartarus Pro", connected: true, layer: layer,
        layerModifier: false, profileName: "Default", bundleId: nil, lastEvent: nil,
        keymapPopupToken: nil, keymapPopupVisible: false, updatedAt: "2026-12-25T00:00:00Z"
      ))
    }
    publisher.addClient(pair[0])
    var bytes = [UInt8](repeating: 0, count: 4096)
    let count = recv(pair[1], &bytes, bytes.count, MSG_DONTWAIT)
    guard count > 4 else { return XCTFail("Missing initial status frame") }
    let length = bytes.prefix(4).reduce(0) { $0 * 256 + Int($1) }
    XCTAssertEqual(length, count - 4)
    let status = try JSONDecoder().decode(DaemonStatus.self, from: Data(bytes[4..<count]))
    XCTAssertTrue(status.connected)
    XCTAssertEqual(status.layer, 3)
    XCTAssertEqual(status.profileName, "Default")
  }

  func testLiveStateResetClearsConnectedEventProfileAndPopup() {
    var liveState = DaemonLiveState()
    liveState.apply(
      DaemonStatus(
        pid: 123,
        deviceName: "Razer Tartarus Pro",
        connected: true,
        layer: 3,
        layerModifier: true,
        profileName: "Photoshop",
        bundleId: "com.adobe.Photoshop",
        lastEvent: "keymap popup",
        keymapPopupToken: 4,
        keymapPopupVisible: true,
        updatedAt: "2026-12-25T00:00:00Z"
      )
    )
    XCTAssertTrue(liveState.deviceConnected)
    XCTAssertEqual(liveState.currentLayer, 3)
    XCTAssertEqual(liveState.profileName, "Photoshop")
    XCTAssertEqual(liveState.lastEvent, "keymap popup")
    XCTAssertTrue(liveState.showKeymapPopup)

    liveState.reset()
    XCTAssertFalse(liveState.deviceConnected)
    XCTAssertEqual(liveState.currentLayer, 1)
    XCTAssertNil(liveState.profileName)
    XCTAssertNil(liveState.lastEvent)
    XCTAssertFalse(liveState.showKeymapPopup)
  }
}
