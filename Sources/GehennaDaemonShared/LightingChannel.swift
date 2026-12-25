import Foundation
import GehennaCore
import GehennaHID

protocol LightingTransport: AnyObject {
  func setReport(type: HIDReportTypeKind, reportId: Int, bytes: [UInt8]) throws
  func getReport(type: HIDReportTypeKind, reportId: Int, length: Int) throws -> [UInt8]
}

extension HIDInputListener: LightingTransport {}

struct LightingRequest: Sendable, Equatable {
  let bytes: [UInt8]
  let eventName: String
}

final class LightingChannel: @unchecked Sendable {
  private let queue = DispatchQueue(label: "gehenna.lighting")
  private let lock = NSLock()
  private let logInputEvents: Bool
  private var transports: [any LightingTransport] = []
  private var activeIndex = 0
  private var generation: UInt64 = 0

  init(logInputEvents: Bool = false) {
    self.logInputEvents = logInputEvents
  }

  var hasTransports: Bool {
    lock.withLock { !transports.isEmpty }
  }

  func replaceTransports(_ newTransports: [any LightingTransport]) {
    lock.withLock {
      transports = newTransports
      activeIndex = 0
      generation &+= 1
    }
  }

  func sendInBackground(_ requests: [LightingRequest]) {
    guard !requests.isEmpty else {
      return
    }
    let expectedGeneration: UInt64? = lock.withLock {
      transports.isEmpty ? nil : generation
    }
    guard let expectedGeneration else {
      return
    }
    queue.async { [self] in
      for request in requests {
        guard perform(request, expectedGeneration: expectedGeneration) != nil else {
          break
        }
      }
    }
  }

  func sendAndWait(_ request: LightingRequest) -> [UInt8]? {
    let expectedGeneration: UInt64? = lock.withLock {
      transports.isEmpty ? nil : generation
    }
    guard let expectedGeneration else {
      return nil
    }
    return queue.sync {
      perform(request, expectedGeneration: expectedGeneration)
    }
  }

  private func perform(_ request: LightingRequest, expectedGeneration: UInt64) -> [UInt8]? {
    let snapshot: (transports: [any LightingTransport], startIndex: Int, generation: UInt64)? = lock.withLock {
      guard generation == expectedGeneration, !transports.isEmpty else {
        return nil
      }
      return (transports, activeIndex, generation)
    }
    guard let snapshot else {
      return nil
    }

    var lastError: Error?
    for offset in 0..<snapshot.transports.count {
      if offset > 0 {
        let isCurrent = lock.withLock { generation == snapshot.generation }
        if !isCurrent {
          return nil
        }
      }
      let index = (snapshot.startIndex + offset) % snapshot.transports.count
      let transport = snapshot.transports[index]
      do {
        try transport.setReport(type: .feature, reportId: 0, bytes: request.bytes)
        let response = try transport.getReport(
          type: .feature,
          reportId: 0,
          length: TartarusProLightingProtocol.reportLength
        )
        lock.withLock {
          if generation == snapshot.generation {
            activeIndex = index
          }
        }
        if !TartarusProLightingProtocol.isSuccessfulResponse(response), logInputEvents {
          print("[lighting] \(request.eventName) non-success status=\(response.first ?? 0)")
        }
        return response
      } catch {
        lastError = error
      }
    }

    let isCurrent = lock.withLock { generation == snapshot.generation }
    if isCurrent, let lastError {
      print("Lighting transport error: \(lastError.localizedDescription)")
    }
    return nil
  }
}
