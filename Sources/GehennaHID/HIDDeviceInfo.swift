import Foundation
import IOKit.hid

public struct HIDMatch: Sendable, Equatable {
  public let vendorId: Int?
  public let productId: Int?
  public let usagePage: Int?
  public let usage: Int?

  public init(
    vendorId: Int? = nil,
    productId: Int? = nil,
    usagePage: Int? = nil,
    usage: Int? = nil
  ) {
    self.vendorId = vendorId
    self.productId = productId
    self.usagePage = usagePage
    self.usage = usage
  }

  func toMatchingDictionary() -> CFDictionary? {
    var dict: [String: Any] = [:]

    if let vendorId {
      dict[kIOHIDVendorIDKey] = vendorId
    }
    if let productId {
      dict[kIOHIDProductIDKey] = productId
    }
    if let usagePage {
      dict[kIOHIDDeviceUsagePageKey] = usagePage
    }
    if let usage {
      dict[kIOHIDDeviceUsageKey] = usage
    }

    if dict.isEmpty {
      return nil
    }

    return dict as CFDictionary
  }
}

public struct HIDFilter: Sendable, Equatable {
  public var vendorId: Int?
  public var productId: Int?
  public var usagePage: Int?
  public var usage: Int?

  public init(
    vendorId: Int? = nil,
    productId: Int? = nil,
    usagePage: Int? = nil,
    usage: Int? = nil
  ) {
    self.vendorId = vendorId
    self.productId = productId
    self.usagePage = usagePage
    self.usage = usage
  }

  public var match: HIDMatch {
    HIDMatch(
      vendorId: vendorId,
      productId: productId,
      usagePage: usagePage,
      usage: usage
    )
  }

  public mutating func parseArguments(_ args: [String], from indexStart: Int) -> (Int, String?) {
    var index = indexStart
    while index < args.count {
      let arg = args[index]
      switch arg {
      case "--vendor":
        index += 1
        guard index < args.count, let value = Self.parseInt(args[index]) else {
          return (index, "Invalid --vendor value")
        }
        vendorId = value
      case "--product":
        index += 1
        guard index < args.count, let value = Self.parseInt(args[index]) else {
          return (index, "Invalid --product value")
        }
        productId = value
      case "--usagePage":
        index += 1
        guard index < args.count, let value = Self.parseInt(args[index]) else {
          return (index, "Invalid --usagePage value")
        }
        usagePage = value
      case "--usage":
        index += 1
        guard index < args.count, let value = Self.parseInt(args[index]) else {
          return (index, "Invalid --usage value")
        }
        usage = value
      default:
        return (index, nil)
      }
      index += 1
    }
    return (index, nil)
  }

  private static func parseInt(_ value: String) -> Int? {
    if value.lowercased().hasPrefix("0x") {
      return Int(value.dropFirst(2), radix: 16)
    }
    return Int(value)
  }
}

public struct HIDDeviceInfo: Sendable, Codable, Equatable {
  public let vendorId: Int
  public let productId: Int
  public let product: String
  public let manufacturer: String
  public let transport: String
  public let usagePage: Int
  public let usage: Int
  public let locationId: Int

  public init(
    vendorId: Int,
    productId: Int,
    product: String,
    manufacturer: String,
    transport: String,
    usagePage: Int,
    usage: Int,
    locationId: Int
  ) {
    self.vendorId = vendorId
    self.productId = productId
    self.product = product
    self.manufacturer = manufacturer
    self.transport = transport
    self.usagePage = usagePage
    self.usage = usage
    self.locationId = locationId
  }
}

extension HIDDeviceInfo {
  static func from(device: IOHIDDevice) -> HIDDeviceInfo {
    HIDDeviceInfo(
      vendorId: device.intProperty(key: kIOHIDVendorIDKey),
      productId: device.intProperty(key: kIOHIDProductIDKey),
      product: device.stringProperty(key: kIOHIDProductKey),
      manufacturer: device.stringProperty(key: kIOHIDManufacturerKey),
      transport: device.stringProperty(key: kIOHIDTransportKey),
      usagePage: device.intProperty(key: kIOHIDDeviceUsagePageKey),
      usage: device.intProperty(key: kIOHIDDeviceUsageKey),
      locationId: device.intProperty(key: kIOHIDLocationIDKey)
    )
  }
}

public enum HIDError: Error, LocalizedError {
  case managerOpenFailed(IOReturn)

  public var errorDescription: String? {
    switch self {
    case .managerOpenFailed(let code):
      if code == kIOReturnExclusiveAccess {
        return "Failed to open IOHIDManager (exclusive access). Another process has seized the device."
      }
      if code == kIOReturnNotPermitted {
        return "Failed to open IOHIDManager (not permitted). Ensure Input Monitoring is granted and start Gehenna without forcing sudo/root."
      }
      return "Failed to open IOHIDManager (IOReturn: \(code))."
    }
  }
}

public struct HIDEnumerator {
  public init() {}

  public func listDevices(match: HIDMatch? = nil) throws -> [HIDDeviceInfo] {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

    if let matching = match?.toMatchingDictionary() {
      IOHIDManagerSetDeviceMatching(manager, matching)
    } else {
      IOHIDManagerSetDeviceMatching(manager, nil)
    }

    let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    guard openResult == kIOReturnSuccess else {
      throw HIDError.managerOpenFailed(openResult)
    }

    defer {
      IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    let devices = devicesFrom(manager: manager)

    return devices.map { device in
      HIDDeviceInfo.from(device: device)
    }
    .sorted { lhs, rhs in
      if lhs.vendorId != rhs.vendorId {
        return lhs.vendorId < rhs.vendorId
      }
      if lhs.productId != rhs.productId {
        return lhs.productId < rhs.productId
      }
      return lhs.product < rhs.product
    }
  }

  public func openDevices(match: HIDMatch? = nil) throws -> [HIDDevice] {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

    if let matching = match?.toMatchingDictionary() {
      IOHIDManagerSetDeviceMatching(manager, matching)
    } else {
      IOHIDManagerSetDeviceMatching(manager, nil)
    }

    let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    guard openResult == kIOReturnSuccess else {
      throw HIDError.managerOpenFailed(openResult)
    }

    defer {
      IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    let devices = devicesFrom(manager: manager)
    return devices.map { HIDDevice(device: $0) }
      .sorted { lhs, rhs in
        if lhs.info.vendorId != rhs.info.vendorId {
          return lhs.info.vendorId < rhs.info.vendorId
        }
        if lhs.info.productId != rhs.info.productId {
          return lhs.info.productId < rhs.info.productId
        }
        return lhs.info.product < rhs.info.product
      }
  }
}

public final class HIDDeviceMonitor {
  public typealias DeviceHandler = (HIDDevice) -> Void

  private let match: HIDMatch?
  private var manager: IOHIDManager?
  private var runLoop: CFRunLoop?
  private var onMatched: DeviceHandler?
  private var onRemoved: DeviceHandler?

  public init(match: HIDMatch? = nil) {
    self.match = match
  }

  public func start(
    onMatched: @escaping DeviceHandler,
    onRemoved: @escaping DeviceHandler
  ) throws -> [HIDDevice] {
    stop()
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

    if let matching = match?.toMatchingDictionary() {
      IOHIDManagerSetDeviceMatching(manager, matching)
    } else {
      IOHIDManagerSetDeviceMatching(manager, nil)
    }

    let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    guard openResult == kIOReturnSuccess else {
      throw HIDError.managerOpenFailed(openResult)
    }

    self.manager = manager
    self.onMatched = onMatched
    self.onRemoved = onRemoved
    let currentRunLoop: CFRunLoop = CFRunLoopGetCurrent()
    self.runLoop = currentRunLoop

    let initialDevices = devicesFrom(manager: manager)
      .map { HIDDevice(device: $0) }
      .sorted { lhs, rhs in
        if lhs.info.vendorId != rhs.info.vendorId {
          return lhs.info.vendorId < rhs.info.vendorId
        }
        if lhs.info.productId != rhs.info.productId {
          return lhs.info.productId < rhs.info.productId
        }
        return lhs.info.product < rhs.info.product
      }

    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceMatchingCallback, context)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, deviceRemovalCallback, context)
    IOHIDManagerScheduleWithRunLoop(manager, currentRunLoop, CFRunLoopMode.defaultMode.rawValue)

    return initialDevices
  }

  public func stop() {
    guard let manager else {
      return
    }

    IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
    if let runLoop {
      IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
    }
    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))

    self.manager = nil
    self.runLoop = nil
    self.onMatched = nil
    self.onRemoved = nil
  }

  deinit {
    stop()
  }

  fileprivate func handleMatched(_ device: IOHIDDevice) {
    onMatched?(HIDDevice(device: device))
  }

  fileprivate func handleRemoved(_ device: IOHIDDevice) {
    onRemoved?(HIDDevice(device: device))
  }
}

private let deviceMatchingCallback: IOHIDDeviceCallback = { context, result, _, device in
  guard let context, result == kIOReturnSuccess else {
    return
  }
  let monitor = Unmanaged<HIDDeviceMonitor>.fromOpaque(context).takeUnretainedValue()
  monitor.handleMatched(device)
}

private let deviceRemovalCallback: IOHIDDeviceCallback = { context, result, _, device in
  guard let context, result == kIOReturnSuccess else {
    return
  }
  let monitor = Unmanaged<HIDDeviceMonitor>.fromOpaque(context).takeUnretainedValue()
  monitor.handleRemoved(device)
}

private func devicesFrom(manager: IOHIDManager) -> [IOHIDDevice] {
  guard let deviceSet = IOHIDManagerCopyDevices(manager) else {
    return []
  }

  let count = CFSetGetCount(deviceSet)
  if count == 0 {
    return []
  }

  var values = [UnsafeRawPointer?](repeating: nil, count: count)
  CFSetGetValues(deviceSet, &values)
  return values.compactMap { pointer in
    guard let pointer else {
      return nil
    }
    return unsafeBitCast(pointer, to: IOHIDDevice.self)
  }
}

extension IOHIDDevice {
  func stringProperty(key: String) -> String {
    guard let value = IOHIDDeviceGetProperty(self, key as CFString) else {
      return ""
    }

    if let stringValue = value as? String {
      return stringValue
    }

    return ""
  }

  func intProperty(key: String) -> Int {
    guard let value = IOHIDDeviceGetProperty(self, key as CFString) else {
      return 0
    }

    if let number = value as? NSNumber {
      return number.intValue
    }

    return 0
  }
}
