import Foundation

public enum HIDKeyMap {
  public static let usageToKeyCode: [Int: Int] = [
    0x04: 0,   // A
    0x05: 11,  // B
    0x06: 8,   // C
    0x07: 2,   // D
    0x08: 14,  // E
    0x09: 3,   // F
    0x0A: 5,   // G
    0x0B: 4,   // H
    0x0C: 34,  // I
    0x0D: 38,  // J
    0x0E: 40,  // K
    0x0F: 37,  // L
    0x10: 46,  // M
    0x11: 45,  // N
    0x12: 31,  // O
    0x13: 35,  // P
    0x14: 12,  // Q
    0x15: 15,  // R
    0x16: 1,   // S
    0x17: 17,  // T
    0x18: 32,  // U
    0x19: 9,   // V
    0x1A: 13,  // W
    0x1B: 7,   // X
    0x1C: 16,  // Y
    0x1D: 6,   // Z
    0x1E: 18,  // 1
    0x1F: 19,  // 2
    0x20: 20,  // 3
    0x21: 21,  // 4
    0x22: 23,  // 5
    0x23: 22,  // 6
    0x24: 26,  // 7
    0x25: 28,  // 8
    0x26: 25,  // 9
    0x27: 29,  // 0
    0x28: 36,  // Return
    0x29: 53,  // Escape
    0x2A: 51,  // Delete (Backspace)
    0x2B: 48,  // Tab
    0x2C: 49,  // Space
    0x2D: 27,  // -
    0x2E: 24,  // =
    0x2F: 33,  // [
    0x30: 30,  // ]
    0x31: 42,  // \\
    0x33: 41,  // ;
    0x34: 39,  // '
    0x35: 50,  // `
    0x36: 43,  // ,
    0x37: 47,  // .
    0x38: 44,  // /
    0x39: 57,  // CapsLock
    0x3A: 122, // F1
    0x3B: 120, // F2
    0x3C: 99,  // F3
    0x3D: 118, // F4
    0x3E: 96,  // F5
    0x3F: 97,  // F6
    0x40: 98,  // F7
    0x41: 100, // F8
    0x42: 101, // F9
    0x43: 109, // F10
    0x44: 103, // F11
    0x45: 111, // F12
    0x4F: 124, // Right
    0x50: 123, // Left
    0x51: 125, // Down
    0x52: 126, // Up
    0xE0: 59,  // L-Ctrl
    0xE1: 56,  // L-Shift
    0xE2: 58,  // L-Alt
    0xE3: 55,  // L-GUI
    0xE4: 62,  // R-Ctrl
    0xE5: 60,  // R-Shift
    0xE6: 61,  // R-Alt
    0xE7: 54   // R-GUI
  ]

  public static func keyCode(forUsage usage: Int) -> Int? {
    usageToKeyCode[usage]
  }

  public static func usage(forKeyCode keyCode: Int) -> Int? {
    keyCodeToUsage[keyCode]
  }

  public static func bindingName(_ usage: Int, modifiers: [HIDModifier]) -> String {
    guard let code = UInt8(exactly: usage) else { return "Unknown key" }
    let key: String
    switch code {
    case 0x4F: key = "→"
    case 0x50: key = "←"
    case 0x51: key = "↓"
    case 0x52: key = "↑"
    default: key = keyName(forUsage: code)
    }
    return (modifiers.map { $0.displayName } + [key]).joined(separator: " + ")
  }

  public static func keyName(forUsage usage: UInt8) -> String {
    switch usage {
    case 0x00: return "None"
    case 0x04...0x1D:
      if let scalar = UnicodeScalar(Int(usage) - 0x04 + 65) {
        return String(Character(scalar))
      }
      return String(format: "Key(0x%02X)", usage)
    case 0x1E...0x26:
      return String(Int(usage) - 0x1E + 1)
    case 0x27: return "0"
    case 0x28: return "Enter"
    case 0x29: return "Escape"
    case 0x2A: return "Backspace"
    case 0x2B: return "Tab"
    case 0x2C: return "Space"
    case 0x2D: return "-"
    case 0x2E: return "="
    case 0x2F: return "["
    case 0x30: return "]"
    case 0x31: return "\\"
    case 0x33: return ";"
    case 0x34: return "'"
    case 0x35: return "`"
    case 0x36: return ","
    case 0x37: return "."
    case 0x38: return "/"
    case 0x39: return "CapsLock"
    case 0x3A...0x45:
      return "F\(Int(usage) - 0x39)"
    case 0x46: return "PrintScreen"
    case 0x47: return "ScrollLock"
    case 0x48: return "Pause"
    case 0x49: return "Insert"
    case 0x4A: return "Home"
    case 0x4B: return "PageUp"
    case 0x4C: return "Delete"
    case 0x4D: return "End"
    case 0x4E: return "PageDown"
    case 0x4F: return "RightArrow"
    case 0x50: return "LeftArrow"
    case 0x51: return "DownArrow"
    case 0x52: return "UpArrow"
    case 0x53: return "NumLock"
    case 0x54: return "Keypad /"
    case 0x55: return "Keypad *"
    case 0x56: return "Keypad -"
    case 0x57: return "Keypad +"
    case 0x58: return "Keypad Enter"
    case 0x59...0x61:
      return "Keypad \(Int(usage) - 0x59 + 1)"
    case 0x62: return "Keypad 0"
    case 0x63: return "Keypad ."
    case 0x64: return "NonUS \\|"
    case 0x65: return "App"
    case 0x66: return "Power"
    case 0x67: return "Keypad ="
    case 0x68...0x73:
      return "F\(Int(usage) - 0x68 + 13)"
    case 0x74: return "Execute"
    case 0x75: return "Help"
    case 0x76: return "Menu"
    case 0x77: return "Select"
    case 0x78: return "Stop"
    case 0x79: return "Again"
    case 0x7A: return "Undo"
    case 0x7B: return "Cut"
    case 0x7C: return "Copy"
    case 0x7D: return "Paste"
    case 0x7E: return "Find"
    case 0x7F: return "Mute"
    case 0x80: return "VolumeUp"
    case 0x81: return "VolumeDown"
    case 0xE0: return "L-Ctrl"
    case 0xE1: return "L-Shift"
    case 0xE2: return "L-Alt"
    case 0xE3: return "L-GUI"
    case 0xE4: return "R-Ctrl"
    case 0xE5: return "R-Shift"
    case 0xE6: return "R-Alt"
    case 0xE7: return "R-GUI"
    default:
      return String(format: "Key(0x%02X)", usage)
    }
  }

  public static func parseUsage(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return nil
    }
    let parsed: Int?
    if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
      let hex = trimmed.dropFirst(2)
      guard !hex.isEmpty, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
        return nil
      }
      parsed = Int(hex, radix: 16)
    } else {
      guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
        return nil
      }
      parsed = Int(trimmed, radix: 10)
    }
    guard let value = parsed, (0...255).contains(value) else {
      return nil
    }
    return value
  }

  private static let keyCodeToUsage: [Int: Int] = {
    var map: [Int: Int] = [:]
    for (usage, keyCode) in usageToKeyCode {
      map[keyCode] = usage
    }
    return map
  }()
}

extension HIDModifier {
  public var displayName: String {
    rawValue.replacingOccurrences(of: "GUI", with: "⌘")
      .replacingOccurrences(of: "Alt", with: "⌥")
      .replacingOccurrences(of: "Shift", with: "⇧")
      .replacingOccurrences(of: "Ctrl", with: "⌃")
  }
}
