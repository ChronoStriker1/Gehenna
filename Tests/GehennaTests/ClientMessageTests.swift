import XCTest
@testable import GehennaDaemonShared

final class ClientMessageTests: XCTestCase {
  func testWaitsForMessageWrittenAfterReadStarts() {
    let sockets = makeNonblockingPair()
    defer { close(sockets.server) }
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) {
      _ = "hello".withCString { write(sockets.client, $0, 5) }
      close(sockets.client)
    }

    XCTAssertEqual(readClientMessage(sockets.server), Data([0x68, 0x65, 0x6C, 0x6C, 0x6F]))
  }

  func testGivesUpOnClientThatNeverCloses() {
    let sockets = makeNonblockingPair()
    defer {
      close(sockets.server)
      close(sockets.client)
    }
    _ = "he".withCString { write(sockets.client, $0, 2) }

    XCTAssertEqual(readClientMessage(sockets.server), Data([0x68, 0x65]))
  }

  private func makeNonblockingPair() -> (server: Int32, client: Int32) {
    var fds: [Int32] = [-1, -1]
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
    XCTAssertEqual(fcntl(fds[0], F_SETFL, O_NONBLOCK), 0)
    return (server: fds[0], client: fds[1])
  }
}
