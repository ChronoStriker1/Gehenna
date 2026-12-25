import Foundation

public struct TartarusProLightingColor: Sendable, Codable, Equatable {
  public let r: UInt8
  public let g: UInt8
  public let b: UInt8

  public init(r: UInt8, g: UInt8, b: UInt8) {
    self.r = r
    self.g = g
    self.b = b
  }

  public static func fromHexString(_ value: String) -> TartarusProLightingColor? {
    let cleaned = value
      .replacingOccurrences(of: "#", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard cleaned.count == 6, let raw = Int(cleaned, radix: 16) else {
      return nil
    }
    let r = UInt8((raw >> 16) & 0xFF)
    let g = UInt8((raw >> 8) & 0xFF)
    let b = UInt8(raw & 0xFF)
    return TartarusProLightingColor(r: r, g: g, b: b)
  }

  public static func layerIndicator(layer: Int) -> TartarusProLightingColor {
    switch layer {
    case 1:
      return TartarusProLightingColor(r: 0xFF, g: 0x00, b: 0x00)
    case 2:
      return TartarusProLightingColor(r: 0x00, g: 0xFF, b: 0x00)
    default:
      return TartarusProLightingColor(r: 0x00, g: 0x00, b: 0xFF)
    }
  }
}

public enum TartarusProLightingEffect: String, CaseIterable, Codable, Sendable {
  case off = "off"
  case `static` = "static"
  case spectrum = "spectrum"
  case waveLeft = "wave-left"
  case waveRight = "wave-right"
  case breathingRandom = "breathing-random"
  case breathingSingle = "breathing-single"
  case breathingDual = "breathing-dual"
  case reactive = "reactive"
  case starlightRandom = "starlight-random"
  case starlightSingle = "starlight-single"
  case starlightDual = "starlight-dual"

  public static func fromString(_ value: String) -> TartarusProLightingEffect? {
    TartarusProLightingEffect(rawValue: value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
  }
}

public enum TartarusProLightingProtocol {
  public static let reportLength = 0x5A
  public static let commandClass: UInt8 = 0x0F
  public static let transactionId: UInt8 = 0x1F
  public static let varStore: UInt8 = 0x01
  public static let zeroLed: UInt8 = 0x00
  public static let sideStripeLed: UInt8 = 0x0B

  // Derived from OpenRazer Tartarus Pro support:
  // - https://github.com/openrazer/openrazer/commit/aae37f193e1da14bb8544e48f729a91d4344d0cf
  // - https://github.com/openrazer/openrazer/commit/24a18d85ba433f8c38976f45d1a3bddd1a751a27
  // - https://github.com/openrazer/openrazer/commit/e81b32df6b02631b804b149fd10278f32796e656
  public static func makeReport(
    commandId: UInt8,
    dataSize: UInt8,
    arguments: [UInt8]
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: reportLength)
    bytes[0] = 0x00 // status: new command
    bytes[1] = transactionId
    bytes[2] = 0x00 // remaining packets (BE)
    bytes[3] = 0x00
    bytes[4] = 0x00 // protocol type
    bytes[5] = dataSize
    bytes[6] = commandClass
    bytes[7] = commandId

    for (index, byte) in arguments.enumerated() {
      bytes[8 + index] = byte
    }

    bytes[88] = calculateCRC(bytes)
    bytes[89] = 0x00
    return bytes
  }

  public static func staticEffectReport(
    color: TartarusProLightingColor,
    ledId: UInt8 = sideStripeLed
  ) -> [UInt8] {
    // Extended matrix static effect payload.
    var args = [UInt8](repeating: 0, count: 9)
    args[0] = varStore
    args[1] = ledId
    args[2] = 0x01 // static effect
    args[5] = 0x01 // required by static effect on this device
    args[6] = color.r
    args[7] = color.g
    args[8] = color.b
    return makeReport(commandId: 0x02, dataSize: 0x09, arguments: args)
  }

  public static func matrixEffectReport(
    effect: TartarusProLightingEffect,
    primaryColor: TartarusProLightingColor = TartarusProLightingColor(r: 0x00, g: 0xFF, b: 0x00),
    secondaryColor: TartarusProLightingColor = TartarusProLightingColor(r: 0x00, g: 0x00, b: 0xFF),
    speed: UInt8 = 0x02
  ) -> [UInt8] {
    switch effect {
    case .off:
      return effectReport(id: 0x00)
    case .static:
      return staticEffectReport(color: primaryColor, ledId: zeroLed)
    case .spectrum:
      return effectReport(id: 0x03)
    case .waveLeft:
      // Tartarus Pro accepts 0x01/0x02 for wave direction.
      return effectReport(id: 0x04, byte3: 0x02, byte4: 0x28)
    case .waveRight:
      return effectReport(id: 0x04, byte3: 0x01, byte4: 0x28)
    case .breathingRandom:
      return effectReport(id: 0x02)
    case .breathingSingle:
      return effectReport(id: 0x02, byte3: 0x01, colors: [primaryColor])
    case .breathingDual:
      return effectReport(id: 0x02, byte3: 0x02, colors: [primaryColor, secondaryColor])
    case .reactive:
      return effectReport(id: 0x05, byte4: max(0x01, min(0x04, speed)), colors: [primaryColor])
    case .starlightRandom:
      return effectReport(id: 0x07, byte4: max(0x01, min(0x03, speed)))
    case .starlightSingle:
      return effectReport(id: 0x07, byte4: max(0x01, min(0x03, speed)), colors: [primaryColor])
    case .starlightDual:
      return effectReport(id: 0x07, byte4: max(0x01, min(0x03, speed)), colors: [primaryColor, secondaryColor])
    }
  }

  private static func effectReport(
    ledId: UInt8 = zeroLed,
    id: UInt8,
    byte3: UInt8 = 0,
    byte4: UInt8 = 0,
    colors: [TartarusProLightingColor] = []
  ) -> [UInt8] {
    var args: [UInt8] = [varStore, ledId, id, byte3, byte4, UInt8(colors.count)]
    for color in colors {
      args.append(contentsOf: [color.r, color.g, color.b])
    }
    return makeReport(commandId: 0x02, dataSize: UInt8(args.count), arguments: args)
  }

  public static func getStaticEffectReport() -> [UInt8] {
    var args = [UInt8](repeating: 0, count: 9)
    args[0] = varStore
    args[1] = sideStripeLed
    args[2] = 0x01 // static effect
    args[5] = 0x01
    return makeReport(commandId: 0x82, dataSize: 0x09, arguments: args)
  }

  public static func brightnessReport(value: UInt8) -> [UInt8] {
    let args: [UInt8] = [varStore, zeroLed, value]
    return makeReport(commandId: 0x04, dataSize: 0x03, arguments: args)
  }

  public static func profileIndicatorReport(layer: Int) -> [UInt8] {
    staticEffectReport(color: TartarusProLightingColor.layerIndicator(layer: layer))
  }

  public static func parseStaticColor(from response: [UInt8]) -> TartarusProLightingColor? {
    guard response.count >= reportLength else {
      return nil
    }
    guard response[6] == commandClass, response[7] == 0x82 else {
      return nil
    }
    let r = response[14]
    let g = response[15]
    let b = response[16]
    return TartarusProLightingColor(r: r, g: g, b: b)
  }

  public static func isSuccessfulResponse(_ response: [UInt8]) -> Bool {
    guard response.count >= reportLength else {
      return false
    }
    return response[0] == 0x02
  }

  public static func calculateCRC(_ report: [UInt8]) -> UInt8 {
    var crc: UInt8 = 0
    for index in 2...87 {
      crc ^= report[index]
    }
    return crc
  }
}
