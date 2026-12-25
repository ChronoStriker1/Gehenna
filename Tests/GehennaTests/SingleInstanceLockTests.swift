import Foundation
@testable import GehennaDaemonShared
import XCTest

final class SingleInstanceLockTests: XCTestCase {
  func testSecondLockFailsUntilFirstIsReleased() {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("gehenna-lock-test-\(UUID().uuidString).lock").path
    defer { try? FileManager.default.removeItem(atPath: path) }

    let first = SingleInstanceLock.acquire(at: path)
    XCTAssertNotNil(first)

    let second = SingleInstanceLock.acquire(at: path)
    XCTAssertNil(second)

    first?.release()

    let third = SingleInstanceLock.acquire(at: path)
    XCTAssertNotNil(third)
    third?.release()
  }

  func testDaemonLockPathUsesSudoInvokingUserWhenRoot() {
    let path = daemonLockPath(uid: 0, sudoUser: "daemon")
    XCTAssertEqual(path, "/var/tmp/gehenna-daemon-1.lock")

    let normalPath = daemonLockPath(uid: 501, sudoUser: "daemon")
    XCTAssertEqual(normalPath, "/var/tmp/gehenna-daemon-501.lock")
  }
}
