import Foundation
import Darwin

public enum DaemonStatusFrame {
  public static let headerSize = MemoryLayout<UInt32>.size
  public static let maximumPayloadSize = 64 * 1024

  public static func payloadLength(from data: Data) -> Int? {
    guard data.count >= headerSize else { return nil }
    let bytes = data.prefix(headerSize)
    let length = bytes.reduce(0) { partial, byte in
      (partial << 8) | Int(byte)
    }
    guard length <= maximumPayloadSize else { return nil }
    return length
  }
}

@discardableResult
public func writeAllToSocket(_ data: Data, fileDescriptor: Int32) -> Bool {
  if data.isEmpty {
    return true
  }

  return data.withUnsafeBytes { bytes in
    guard let baseAddress = bytes.baseAddress else { return false }
    var offset = 0
    while offset < bytes.count {
      let result = Darwin.write(
        fileDescriptor,
        baseAddress.advanced(by: offset),
        bytes.count - offset
      )
      if result > 0 {
        offset += result
      } else if result < 0, errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return true
  }
}
