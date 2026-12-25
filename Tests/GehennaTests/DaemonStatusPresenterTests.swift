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
