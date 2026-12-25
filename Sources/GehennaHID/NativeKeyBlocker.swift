import Foundation
import IOKit.hid
import IOKit.hidsystem

public struct KeyUsageMapping: Hashable, Sendable {
  public let source: UInt64
  public let destination: UInt64

  public init(source: UInt64, destination: UInt64) {
    self.source = source
    self.destination = destination
  }
}

public protocol NativeKeyboardService {
  var identifier: UInt64 { get }
  func keyMapping() -> [KeyUsageMapping]
  func setKeyMapping(_ mapping: [KeyUsageMapping]) -> Bool
}

public final class NativeKeyBlocker: @unchecked Sendable {
  public static let blockedMapping: [KeyUsageMapping] = (0x04...0xE7).map { usage in
    KeyUsageMapping(source: 0x7_0000_0000 | usage, destination: 0x7_0000_0000)
  }

  private let keyboards: () -> [NativeKeyboardService]
  private let lock = NSLock()
  private var previousMappings: [UInt64: [KeyUsageMapping]] = [:]
  private var stopped = false

  public init(keyboards: @escaping () -> [NativeKeyboardService]) {
    self.keyboards = keyboards
  }

  public convenience init(vendorId: Int, productId: Int) {
    self.init(keyboards: { hidKeyboardServices(vendorId: vendorId, productId: productId) })
  }

  public func block() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !stopped else {
      return false
    }
    let services = keyboards()
    let present = Set(services.map(\.identifier))
    previousMappings = previousMappings.filter { present.contains($0.key) }
    for service in services where !isBlocked(service) {
      previousMappings[service.identifier] = service.keyMapping()
      _ = service.setKeyMapping(Self.blockedMapping)
    }
    guard !services.isEmpty, services.allSatisfy(isBlocked) else {
      restore()
      return false
    }
    return true
  }

  public func unblock() {
    lock.lock()
    defer { lock.unlock() }
    restore()
  }

  public func stop() {
    lock.lock()
    defer { lock.unlock() }
    stopped = true
    restore()
  }

  private func restore() {
    for service in keyboards() where isBlocked(service) {
      _ = service.setKeyMapping(previousMappings[service.identifier] ?? [])
    }
    previousMappings.removeAll()
  }

  private func isBlocked(_ service: NativeKeyboardService) -> Bool {
    Set(service.keyMapping()) == Set(Self.blockedMapping)
  }
}

private struct HIDKeyboardService: NativeKeyboardService {
  let client: IOHIDEventSystemClient
  let service: IOHIDServiceClient

  var identifier: UInt64 {
    (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value ?? 0
  }

  func keyMapping() -> [KeyUsageMapping] {
    let value = IOHIDServiceClientCopyProperty(service, kIOHIDUserKeyUsageMapKey as CFString)
    return (value as? [[String: NSNumber]] ?? []).compactMap { entry in
      guard let source = entry[kIOHIDKeyboardModifierMappingSrcKey],
            let destination = entry[kIOHIDKeyboardModifierMappingDstKey] else {
        return nil
      }
      return KeyUsageMapping(source: source.uint64Value, destination: destination.uint64Value)
    }
  }

  func setKeyMapping(_ mapping: [KeyUsageMapping]) -> Bool {
    let value = mapping.map { entry in
      [
        kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: entry.source),
        kIOHIDKeyboardModifierMappingDstKey: NSNumber(value: entry.destination)
      ]
    }
    return IOHIDServiceClientSetProperty(service, kIOHIDUserKeyUsageMapKey as CFString, value as CFArray)
  }
}

private func hidKeyboardServices(vendorId: Int, productId: Int) -> [NativeKeyboardService] {
  let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
  let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
  return services.compactMap { service in
    guard (IOHIDServiceClientCopyProperty(service, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue == vendorId,
          (IOHIDServiceClientCopyProperty(service, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue == productId,
          IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0 else {
      return nil
    }
    return HIDKeyboardService(client: client, service: service)
  }
}
