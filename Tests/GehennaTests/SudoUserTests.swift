import XCTest
@testable import GehennaDaemonShared

final class SudoUserTests: XCTestCase {
  func testRootDaemonUsesTheUserWhoRanSudo() {
    XCTAssertEqual(sudoInvokingUser(uid: 0, sudoUser: "daemon")?.pointee.pw_uid, 1)
  }

  func testUnprivilegedDaemonIgnoresSudoUser() {
    XCTAssertNil(sudoInvokingUser(uid: 501, sudoUser: "root"))
    XCTAssertNil(sudoInvokingUser(uid: 501, sudoUser: "daemon"))
  }

  func testRootDaemonWithoutAnotherUserStaysRoot() {
    XCTAssertEqual(sudoInvokingUser(uid: 0, sudoUser: "root")?.pointee.pw_uid, 0)
    XCTAssertNil(sudoInvokingUser(uid: 0, sudoUser: nil))
    XCTAssertNil(sudoInvokingUser(uid: 0, sudoUser: "no-such-user"))
  }

  func testControlSocketPathUsesSudoInvokingUserWhenRoot() {
    XCTAssertEqual(controlSocketPath(uid: 0, sudoUser: "daemon"), "/var/tmp/gehenna-control-1.sock")
    XCTAssertEqual(controlSocketPath(uid: 501, sudoUser: "daemon"), "/var/tmp/gehenna-control-501.sock")
    XCTAssertEqual(controlSocketPath(uid: 0, sudoUser: nil), "/var/tmp/gehenna-control-0.sock")
  }
}
