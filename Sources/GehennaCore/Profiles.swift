import Foundation

public struct LayeredProfile: Sendable, Codable, Equatable {
  public let id: UUID
  public let name: String
  public var perAppBundleId: String?
  public var dpadMode: DPadMode?
  public var layers: [String: [String: Action]]

  public init(
    id: UUID,
    name: String,
    perAppBundleId: String? = nil,
    dpadMode: DPadMode? = nil,
    layers: [String: [String: Action]]
  ) {
    self.id = id
    self.name = name
    self.perAppBundleId = perAppBundleId
    self.dpadMode = dpadMode
    self.layers = layers
  }
}

public enum DPadMode: String, Codable, Sendable, CaseIterable {
  case fourWay = "fourWay"
  case eightWay = "eightWay"
}

public struct ProfilesConfig: Sendable, Codable, Equatable {
  public let version: Int
  public let activeProfileId: UUID?
  public let profiles: [LayeredProfile]

  public init(version: Int, activeProfileId: UUID? = nil, profiles: [LayeredProfile]) {
    self.version = version
    self.activeProfileId = activeProfileId
    self.profiles = profiles
  }
}
