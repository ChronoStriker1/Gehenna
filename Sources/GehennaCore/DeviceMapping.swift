import Foundation

public struct DeviceIdentity: Sendable, Codable, Equatable {
  public let vendorId: Int
  public let productId: Int
  public let name: String

  public init(vendorId: Int, productId: Int, name: String) {
    self.vendorId = vendorId
    self.productId = productId
    self.name = name
  }
}

public struct DeviceLayout: Sendable, Codable, Equatable {
  public let name: String
  public let rows: [[String]]
  public let labels: [String: String]

  public init(name: String, rows: [[String]], labels: [String: String]) {
    self.name = name
    self.rows = rows
    self.labels = labels
  }
}

public enum InputKind: String, Codable, Sendable {
  case button
  case axis
}

public enum HIDModifier: String, Codable, Sendable, CaseIterable, Hashable {
  case leftControl = "L-Ctrl"
  case leftShift = "L-Shift"
  case leftAlt = "L-Alt"
  case leftGUI = "L-GUI"
  case rightControl = "R-Ctrl"
  case rightShift = "R-Shift"
  case rightAlt = "R-Alt"
  case rightGUI = "R-GUI"
}

public struct HIDInputIdentifier: Sendable, Codable, Hashable {
  public let interface: Int
  public let usagePage: Int
  public let usage: Int
  public let modifiers: [HIDModifier]?

  public init(
    interface: Int,
    usagePage: Int,
    usage: Int,
    modifiers: [HIDModifier]? = nil
  ) {
    self.interface = interface
    self.usagePage = usagePage
    self.usage = usage
    self.modifiers = modifiers
  }
}

public struct InputDefinition: Sendable, Codable, Equatable {
  public let kind: InputKind
  public let hid: HIDInputIdentifier

  public init(kind: InputKind, hid: HIDInputIdentifier) {
    self.kind = kind
    self.hid = hid
  }
}

public struct DeviceMapping: Sendable, Codable, Equatable {
  public let version: Int
  public let device: DeviceIdentity
  public let layout: DeviceLayout
  public let inputs: [String: InputDefinition]

  public init(
    version: Int,
    device: DeviceIdentity,
    layout: DeviceLayout,
    inputs: [String: InputDefinition]
  ) {
    self.version = version
    self.device = device
    self.layout = layout
    self.inputs = inputs
  }
}

public enum ConfigFileError: Error, LocalizedError {
  case fileNotFound(kind: String)
  case decodeFailed(kind: String, underlying: Error)

  public var errorDescription: String? {
    switch self {
    case let .fileNotFound(kind):
      return "\(kind) file not found."
    case let .decodeFailed(kind, underlying):
      return "Failed to decode \(kind.lowercased()) file: \(underlying.localizedDescription)"
    }
  }
}

public enum JSONConfigLoader {
  public static func load<T: Decodable>(_ type: T.Type, from url: URL, kind: String) throws -> T {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw ConfigFileError.fileNotFound(kind: kind)
    }

    let data = try Data(contentsOf: url)
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw ConfigFileError.decodeFailed(kind: kind, underlying: error)
    }
  }

  public static func save<T: Encodable>(
    _ value: T,
    to url: URL,
    outputFormatting: JSONEncoder.OutputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
  ) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = outputFormatting
    let data = try encoder.encode(value)
    try data.write(to: url, options: .atomic)
  }
}
