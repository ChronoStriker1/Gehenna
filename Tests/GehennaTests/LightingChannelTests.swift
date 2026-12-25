import Foundation
import GehennaCore
import GehennaHID
@testable import GehennaDaemonShared
import XCTest

private enum FakeLightingError: Error {
  case timeout
}

private final class FakeLightingTransport: LightingTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedSetPayloads: [[UInt8]] = []
  private let onGet: ([UInt8]) throws -> [UInt8]
  private let onSet: ([UInt8]) throws -> Void
  private var lastPayload: [UInt8] = []

  init(
    onSet: @escaping ([UInt8]) throws -> Void = { _ in },
    onGet: @escaping ([UInt8]) throws -> [UInt8]
  ) {
    self.onSet = onSet
    self.onGet = onGet
  }

  var setPayloads: [[UInt8]] {
    lock.withLock { recordedSetPayloads }
  }

  func setReport(type: HIDReportTypeKind, reportId: Int, bytes: [UInt8]) throws {
    lock.withLock {
      recordedSetPayloads.append(bytes)
      lastPayload = bytes
    }
    try onSet(bytes)
  }

  func getReport(type: HIDReportTypeKind, reportId: Int, length: Int) throws -> [UInt8] {
    let payload = lock.withLock { lastPayload }
    return try onGet(payload)
  }
}

final class LightingChannelTests: XCTestCase {
  private static func okResponse(tag: UInt8) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: TartarusProLightingProtocol.reportLength)
    bytes[0] = 0x02
    bytes[1] = tag
    return bytes
  }

  func testSendInBackgroundAndReplaceTransportsReturnWhileBlocked() {
    let enteredGet = DispatchSemaphore(value: 0)
    let releaseGet = DispatchSemaphore(value: 0)
    let exitedGet = DispatchSemaphore(value: 0)

    let blockingTransport = FakeLightingTransport { _ in
      enteredGet.signal()
      releaseGet.wait()
      exitedGet.signal()
      return Self.okResponse(tag: 1)
    }

    let channel = LightingChannel()
    channel.replaceTransports([blockingTransport])

    let request = LightingRequest(bytes: [0x01], eventName: "first")
    let sendReturned = DispatchSemaphore(value: 0)
    let replaceReturned = DispatchSemaphore(value: 0)
    var sendDone = false
    var replaceDone = false

    defer {
      releaseGet.signal()
      _ = exitedGet.wait(timeout: .now() + 1.0)
      if !sendDone {
        _ = sendReturned.wait(timeout: .now() + 1.0)
      }
      if !replaceDone {
        _ = replaceReturned.wait(timeout: .now() + 1.0)
      }
    }

    DispatchQueue.global().async {
      channel.sendInBackground([request])
      sendReturned.signal()
    }
    let sendResult = sendReturned.wait(timeout: .now() + 1.0)
    sendDone = sendResult == .success
    XCTAssertEqual(sendResult, .success)
    XCTAssertEqual(enteredGet.wait(timeout: .now() + 1.0), .success)

    DispatchQueue.global().async {
      channel.replaceTransports([])
      replaceReturned.signal()
    }
    let replaceResult = replaceReturned.wait(timeout: .now() + 1.0)
    replaceDone = replaceResult == .success
    XCTAssertEqual(replaceResult, .success)
  }

  func testQueuedRequestsForReplacedTransportsNeverReachOldOrNewTransport() {
    let enteredGet = DispatchSemaphore(value: 0)
    let releaseGet = DispatchSemaphore(value: 0)
    let exitedGet = DispatchSemaphore(value: 0)

    let oldTransport = FakeLightingTransport { payload in
      if payload == [0x01] {
        enteredGet.signal()
        releaseGet.wait()
        exitedGet.signal()
      }
      return Self.okResponse(tag: 1)
    }
    let newTransport = FakeLightingTransport { _ in
      Self.okResponse(tag: 2)
    }

    let channel = LightingChannel()
    channel.replaceTransports([oldTransport])
    var exited = false

    defer {
      releaseGet.signal()
      if !exited {
        _ = exitedGet.wait(timeout: .now() + 1.0)
      }
    }

    channel.sendInBackground([LightingRequest(bytes: [0x01], eventName: "inflight")])
    XCTAssertEqual(enteredGet.wait(timeout: .now() + 1.0), .success)

    channel.sendInBackground([
      LightingRequest(bytes: [0x02], eventName: "stale-a"),
      LightingRequest(bytes: [0x03], eventName: "stale-b")
    ])
    channel.replaceTransports([newTransport])

    releaseGet.signal()
    let exitResult = exitedGet.wait(timeout: .now() + 1.0)
    exited = exitResult == .success
    XCTAssertEqual(exitResult, .success)

    let response = channel.sendAndWait(LightingRequest(bytes: [0x04], eventName: "fresh"))
    XCTAssertEqual(response, Self.okResponse(tag: 2))
    XCTAssertEqual(oldTransport.setPayloads, [[0x01]])
    XCTAssertEqual(newTransport.setPayloads, [[0x04]])
  }

  func testFailedRequestSkipsRestOfBackgroundList() {
    let transport = FakeLightingTransport { payload in
      if payload == [0x01] {
        throw FakeLightingError.timeout
      }
      return Self.okResponse(tag: 9)
    }

    let channel = LightingChannel()
    channel.replaceTransports([transport])

    channel.sendInBackground([
      LightingRequest(bytes: [0x01], eventName: "fails"),
      LightingRequest(bytes: [0x02], eventName: "skipped-1"),
      LightingRequest(bytes: [0x03], eventName: "skipped-2")
    ])

    let sentinel = channel.sendAndWait(LightingRequest(bytes: [0x99], eventName: "sentinel"))
    XCTAssertEqual(sentinel, Self.okResponse(tag: 9))
    XCTAssertEqual(transport.setPayloads, [[0x01], [0x99]])
  }

  func testFallsBackToSecondTransportAndRemembersItForNextRequest() {
    let failingTransport = FakeLightingTransport { _ in
      throw FakeLightingError.timeout
    }
    let workingTransport = FakeLightingTransport { _ in
      Self.okResponse(tag: 7)
    }

    let channel = LightingChannel()
    channel.replaceTransports([failingTransport, workingTransport])

    let first = channel.sendAndWait(LightingRequest(bytes: [0x10], eventName: "first"))
    XCTAssertEqual(first, Self.okResponse(tag: 7))
    XCTAssertEqual(failingTransport.setPayloads, [[0x10]])
    XCTAssertEqual(workingTransport.setPayloads, [[0x10]])

    let second = channel.sendAndWait(LightingRequest(bytes: [0x20], eventName: "second"))
    XCTAssertEqual(second, Self.okResponse(tag: 7))
    XCTAssertEqual(failingTransport.setPayloads, [[0x10]])
    XCTAssertEqual(workingTransport.setPayloads, [[0x10], [0x20]])
  }
}
