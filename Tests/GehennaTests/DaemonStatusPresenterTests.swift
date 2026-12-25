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
}
