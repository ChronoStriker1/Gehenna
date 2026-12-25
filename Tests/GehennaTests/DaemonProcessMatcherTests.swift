@testable import GehennaDaemonShared
import XCTest

final class DaemonProcessMatcherTests: XCTestCase {
  func testMatchesStandaloneDaemonAndGuiDaemonModeOnly() {
    XCTAssertTrue(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "GehennaDaemon",
        arguments: "/Users/dev/Gehenna/.build/debug/GehennaDaemon --enable-output"
      )
    )
    XCTAssertTrue(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "GehennaApp",
        arguments: "/Applications/My Apps/Gehenna.app/Contents/MacOS/GehennaApp --gehenna-daemon-mode --enable-output"
      )
    )
    XCTAssertFalse(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "GehennaApp",
        arguments: "/Applications/Gehenna.app/Contents/MacOS/GehennaApp"
      )
    )
    XCTAssertFalse(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "vim",
        arguments: "vim Sources/GehennaDaemonShared/DaemonRuntime.swift"
      )
    )
    XCTAssertFalse(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "swift-build",
        arguments: "swift-build --product GehennaDaemon --gehenna-daemon-mode"
      )
    )
    XCTAssertFalse(
      DaemonProcessMatcher.isDaemonCommand(
        processName: "GehennaApp",
        arguments: "/Applications/Gehenna.app/Contents/MacOS/GehennaApp --not-gehenna-daemon-mode"
      )
    )
  }

  func testParseDaemonAppPIDsFiltersOutGuiProcessAndCurrentPID() {
    let psOutput = """
      100 /Applications/Gehenna.app/Contents/MacOS/GehennaApp
      200 /Applications/Gehenna.app/Contents/MacOS/GehennaApp --gehenna-daemon-mode --enable-output
      300 /Applications/My Apps/Gehenna.app/Contents/MacOS/GehennaApp --gehenna-daemon-mode --seize
      400 /Applications/Gehenna.app/Contents/MacOS/GehennaApp --gehenna-daemon-mode-fake
    """

    XCTAssertEqual(
      DaemonProcessMatcher.parseDaemonAppPIDs(fromPsOutput: psOutput, excluding: 200),
      [300]
    )
    XCTAssertEqual(
      DaemonProcessMatcher.parseDaemonAppPIDs(fromPsOutput: psOutput, excluding: 100),
      [200, 300]
    )
  }
}
