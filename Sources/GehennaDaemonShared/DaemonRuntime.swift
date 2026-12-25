import Foundation
import GehennaCore
import GehennaHID
import ApplicationServices
import Darwin

struct DaemonConfig {
  let mappingPath: String?
  let profilesPath: String?
  let macrosPath: String?
  let enableOutput: Bool
  let seize: Bool
  let blockNativeKeys: Bool
  let injectOnRelease: Bool
  let logInputEvents: Bool
  let seizeFallback: Bool
  let enableLighting: Bool
  let lightingBrightness: UInt8?
  let lightingStaticColor: TartarusProLightingColor?
  let lightingEffect: TartarusProLightingEffect?
  let lightingEffectColor1: TartarusProLightingColor?
  let lightingEffectColor2: TartarusProLightingColor?
  let lightingEffectSpeed: UInt8?
}

struct InputKey: Hashable {
  let interface: Int
  let usagePage: Int
  let usage: Int
  let modifiers: [HIDModifier]
}

struct InputEvent {
  let inputId: String
  let state: String
  let value: Int?
  let layer: Int
  let layerModifier: Bool
}

struct RuntimeReloadResult: Equatable {
  let profilesReloaded: Bool
  let macrosReloaded: Bool
  let profilesError: String?
  let macrosError: String?

  var succeeded: Bool {
    profilesError == nil && macrosError == nil
  }
}

final class RuntimeState: @unchecked Sendable {
  private let queue = DispatchQueue(label: "gehenna.runtime")
  private var profilesConfig: ProfilesConfig?
  private var macroLookup: [UUID: Macro]

  init(profilesConfig: ProfilesConfig?, macroLookup: [UUID: Macro]) {
    self.profilesConfig = profilesConfig
    self.macroLookup = macroLookup
  }

  func update(profilesConfig: ProfilesConfig?, macroLookup: [UUID: Macro]) {
    queue.sync {
      self.profilesConfig = profilesConfig
      self.macroLookup = macroLookup
    }
  }

  func reload(
    loadProfiles: () throws -> ProfilesConfig,
    loadMacros: () throws -> MacroLibrary
  ) -> RuntimeReloadResult {
    var loadedProfiles: ProfilesConfig?
    var profilesError: String?
    do {
      loadedProfiles = try loadProfiles()
    } catch {
      profilesError = error.localizedDescription
    }

    var loadedMacros: [UUID: Macro]?
    var macrosError: String?
    do {
      loadedMacros = try loadMacros().lookupById()
    } catch {
      macrosError = error.localizedDescription
    }

    queue.sync {
      if let loadedProfiles {
        self.profilesConfig = loadedProfiles
      }
      if let loadedMacros {
        self.macroLookup = loadedMacros
      }
    }

    return RuntimeReloadResult(
      profilesReloaded: loadedProfiles != nil,
      macrosReloaded: loadedMacros != nil,
      profilesError: profilesError,
      macrosError: macrosError
    )
  }

  func snapshot() -> (ProfilesConfig?, [UUID: Macro]) {
    queue.sync {
      (profilesConfig, macroLookup)
    }
  }
}

public struct DaemonStatus: Codable {
  public let pid: Int
  public let deviceName: String
  public let connected: Bool
  public let layer: Int
  public let layerModifier: Bool
  public let profileName: String?
  public let bundleId: String?
  public let lastEvent: String?
  public let keymapPopupToken: Int?
  public let keymapPopupVisible: Bool
  public let updatedAt: String
}

private let modifierOrder: [HIDModifier] = [
  .leftControl,
  .leftShift,
  .leftAlt,
  .leftGUI,
  .rightControl,
  .rightShift,
  .rightAlt,
  .rightGUI
]

func normalizedModifiers(_ modifiers: [HIDModifier]?) -> [HIDModifier] {
  let list = modifiers ?? []
  return list.sorted {
    (modifierOrder.firstIndex(of: $0) ?? Int.max) < (modifierOrder.firstIndex(of: $1) ?? Int.max)
  }
}

func parseArgs(arguments: [String]) -> DaemonConfig {
  var args = arguments
  if !args.isEmpty {
    args.removeFirst()
  }

  var mappingPath: String?
  var profilesPath: String?
  var macrosPath: String?
  var enableOutput = false
  var seize = false
  var blockNativeKeys = false
  var injectOnRelease = true
  var logInputEvents = false
  var seizeFallback = false
  var enableLighting = true
  var lightingBrightness: UInt8?
  var lightingStaticColor: TartarusProLightingColor?
  var lightingEffect: TartarusProLightingEffect?
  var lightingEffectColor1: TartarusProLightingColor?
  var lightingEffectColor2: TartarusProLightingColor?
  var lightingEffectSpeed: UInt8?
  var index = 0
  while index < args.count {
    let arg = args[index]
    switch arg {
    case "--mapping":
      index += 1
      if index < args.count {
        mappingPath = args[index]
      }
    case "--profiles":
      index += 1
      if index < args.count {
        profilesPath = args[index]
      }
    case "--macros":
      index += 1
      if index < args.count {
        macrosPath = args[index]
      }
    case "--enable-output":
      enableOutput = true
      blockNativeKeys = true
    case "--seize":
      seize = true
    case "--seize-fallback":
      seizeFallback = true
    case "--allow-native":
      blockNativeKeys = false
    case "--inject-release":
      injectOnRelease = true
    case "--log-input":
      logInputEvents = true
    case "--no-lighting":
      enableLighting = false
    case "--lighting-brightness":
      index += 1
      if index < args.count, let value = Int(args[index]), (0...255).contains(value) {
        lightingBrightness = UInt8(value)
      }
    case "--lighting-static":
      index += 1
      if index < args.count {
        lightingStaticColor = TartarusProLightingColor.fromHexString(args[index])
      }
    case "--lighting-effect":
      index += 1
      if index < args.count {
        lightingEffect = TartarusProLightingEffect.fromString(args[index])
      }
    case "--lighting-effect-color1":
      index += 1
      if index < args.count {
        lightingEffectColor1 = TartarusProLightingColor.fromHexString(args[index])
      }
    case "--lighting-effect-color2":
      index += 1
      if index < args.count {
        lightingEffectColor2 = TartarusProLightingColor.fromHexString(args[index])
      }
    case "--lighting-effect-speed":
      index += 1
      if index < args.count, let value = Int(args[index]), (0...255).contains(value) {
        lightingEffectSpeed = UInt8(value)
      }
    default:
      break
    }
    index += 1
  }

  return DaemonConfig(
    mappingPath: mappingPath,
    profilesPath: profilesPath,
    macrosPath: macrosPath,
    enableOutput: enableOutput,
    seize: seize,
    blockNativeKeys: blockNativeKeys,
    injectOnRelease: injectOnRelease,
    logInputEvents: logInputEvents,
    seizeFallback: seizeFallback,
    enableLighting: enableLighting,
    lightingBrightness: lightingBrightness,
    lightingStaticColor: lightingStaticColor,
    lightingEffect: lightingEffect,
    lightingEffectColor1: lightingEffectColor1,
    lightingEffectColor2: lightingEffectColor2,
    lightingEffectSpeed: lightingEffectSpeed
  )
}

func defaultMappingURL() -> URL? {
  let fm = FileManager.default
  if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
    let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
      .appendingPathComponent("device-mapping.json")
    if fm.fileExists(atPath: path.path) {
      return path
    }
  }

  let local = URL(fileURLWithPath: "configs/tartarus-pro.windows-default.json")
  if fm.fileExists(atPath: local.path) {
    return local
  }

  return nil
}

func defaultProfilesURL() -> URL? {
  let fm = FileManager.default
  if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
    let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
      .appendingPathComponent("profiles.json")
    if fm.fileExists(atPath: path.path) {
      return path
    }
  }

  let local = URL(fileURLWithPath: "configs/profiles.json")
  if fm.fileExists(atPath: local.path) {
    return local
  }

  return nil
}

func defaultMacrosURL() -> URL? {
  let fm = FileManager.default
  if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
    let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
      .appendingPathComponent("macros.json")
    if fm.fileExists(atPath: path.path) {
      return path
    }
  }

  let local = URL(fileURLWithPath: "configs/macros.json")
  if fm.fileExists(atPath: local.path) {
    return local
  }

  return nil
}

func sudoInvokingUser(
  uid: uid_t = getuid(),
  sudoUser: String? = ProcessInfo.processInfo.environment["SUDO_USER"]
) -> UnsafeMutablePointer<passwd>? {
  guard uid == 0, let sudoUser else { return nil }
  return getpwnam(sudoUser)
}

func statusFileURL() -> URL? {
  let fm = FileManager.default
  if let pw = sudoInvokingUser() {
    let home = String(cString: pw.pointee.pw_dir)
    let base = URL(fileURLWithPath: home)
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Application Support", isDirectory: true)
    let dir = base.appendingPathComponent("Gehenna", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("status.json")
  }

  guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
    return nil
  }
  let dir = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
  try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir.appendingPathComponent("status.json")
}

final class StatusPublisher {
  private let queue = DispatchQueue(label: "gehenna.status.publisher")
  private var clients: [Int32] = []

  func addClient(_ fd: Int32) {
    queue.sync {
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      clients.append(fd)
    }
  }

  func publish(_ status: DaemonStatus) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    guard let payload = try? encoder.encode(status) else { return }
    var closed: [Int32] = []
    queue.sync {
      for fd in clients {
        var length = UInt32(payload.count).bigEndian
        let headerResult = withUnsafeBytes(of: &length) { ptr in
          write(fd, ptr.baseAddress, ptr.count)
        }
        if headerResult != MemoryLayout<UInt32>.size {
          closed.append(fd)
          continue
        }
        let bodyResult = payload.withUnsafeBytes { ptr in
          write(fd, ptr.baseAddress, payload.count)
        }
        if bodyResult != payload.count {
          closed.append(fd)
        }
      }
      if !closed.isEmpty {
        clients.removeAll { fd in
          if closed.contains(fd) {
            close(fd)
            return true
          }
          return false
        }
      }
    }
  }
}

public struct DaemonLiveState: Equatable, Sendable {
  public var currentLayer: Int = 1
  public var deviceConnected: Bool = false
  public var lastEvent: String? = nil
  public var profileName: String? = nil
  public var showKeymapPopup: Bool = false
  public var lastKeymapPopupToken: Int = 0

  public init() {}

  public mutating func apply(_ status: DaemonStatus) {
    currentLayer = status.layer
    deviceConnected = status.connected
    lastEvent = status.lastEvent
    profileName = status.profileName
    showKeymapPopup = status.keymapPopupVisible
    if let token = status.keymapPopupToken, token > lastKeymapPopupToken {
      lastKeymapPopupToken = token
    }
  }

  public mutating func reset() {
    currentLayer = 1
    deviceConnected = false
    lastEvent = nil
    profileName = nil
    showKeymapPopup = false
  }
}

public struct DaemonStatusPresenter: Equatable, Sendable {
  public private(set) var status: String = "Idle"
  public private(set) var isRunning: Bool = false
  private var stickyForRunningState: Bool? = nil
  private var expiresAt: Date? = nil

  public init() {}

  public mutating func setMessage(_ message: String, forRunningState runningState: Bool? = nil, now: Date = Date()) {
    status = message
    stickyForRunningState = runningState ?? isRunning
    expiresAt = runningState == nil ? now.addingTimeInterval(10) : nil
  }

  public mutating func refresh(isRunning running: Bool, pid: pid_t, force: Bool = false, now: Date = Date()) -> String {
    isRunning = running
    let expired = expiresAt.map { now >= $0 } ?? false
    if force || expired || stickyForRunningState == nil || stickyForRunningState != running {
      stickyForRunningState = nil
      expiresAt = nil
      status = running ? "Running (pid \(pid))" : "Stopped"
    }
    return status
  }
}

public enum DaemonProcessMatcher {
  public static let daemonModeFlag = "--gehenna-daemon-mode"

  public static func isDaemonCommand(processName: String, arguments: String) -> Bool {
    if processName == "GehennaDaemon" {
      return true
    }
    if processName == "GehennaApp" {
      return hasDaemonModeFlag(in: arguments)
    }
    return false
  }

  public static func hasDaemonModeFlag(in arguments: String) -> Bool {
    arguments.split(whereSeparator: \.isWhitespace).contains { $0 == daemonModeFlag }
  }

  public static func parseDaemonAppPIDs(fromPsOutput output: String, excluding currentPID: pid_t = getpid()) -> [pid_t] {
    var result: [pid_t] = []
    for line in output.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }
      let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard parts.count == 2,
            let pid = pid_t(parts[0]),
            pid != currentPID else {
        continue
      }
      if hasDaemonModeFlag(in: String(parts[1])) {
        result.append(pid)
      }
    }
    return result
  }
}

enum DaemonError: Error, LocalizedError {
  case alreadyRunning

  var errorDescription: String? {
    switch self {
    case .alreadyRunning:
      return "Another Gehenna daemon instance is already running."
    }
  }
}

func daemonLockPath(
  uid: uid_t = getuid(),
  sudoUser: String? = ProcessInfo.processInfo.environment["SUDO_USER"]
) -> String {
  if let pw = sudoInvokingUser(uid: uid, sudoUser: sudoUser) {
    return "/var/tmp/gehenna-daemon-\(pw.pointee.pw_uid).lock"
  }
  return "/var/tmp/gehenna-daemon-\(uid).lock"
}

final class SingleInstanceLock: @unchecked Sendable {
  private var fd: Int32 = -1

  static func acquire(at path: String = daemonLockPath()) -> SingleInstanceLock? {
    let fd = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else {
      return nil
    }
    if let pw = sudoInvokingUser() {
      _ = fchown(fd, pw.pointee.pw_uid, pw.pointee.pw_gid)
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      return nil
    }
    _ = ftruncate(fd, 0)
    let pidString = "\(getpid())\n"
    _ = pidString.withCString { ptr in
      write(fd, ptr, strlen(ptr))
    }
    let lock = SingleInstanceLock()
    lock.fd = fd
    return lock
  }

  static func acquire(at path: String = daemonLockPath(), waitingUpTo seconds: TimeInterval) -> SingleInstanceLock? {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
      if let lock = acquire(at: path) {
        return lock
      }
      guard Date() < deadline else {
        return nil
      }
      usleep(50_000)
    }
  }

  func release() {
    guard fd >= 0 else {
      return
    }
    _ = flock(fd, LOCK_UN)
    close(fd)
    fd = -1
  }

  deinit {
    release()
  }
}

public func statusSocketPath(
  uid: uid_t = getuid(),
  sudoUser: String? = ProcessInfo.processInfo.environment["SUDO_USER"]
) -> String {
  if let pw = sudoInvokingUser(uid: uid, sudoUser: sudoUser) {
    let resolvedUid = pw.pointee.pw_uid
    return "/var/tmp/gehenna-status-\(resolvedUid).sock"
  }
  return "/var/tmp/gehenna-status-\(uid).sock"
}

func startStatusServer(publisher: StatusPublisher) -> DispatchSourceRead? {
  let path = statusSocketPath()
  _ = unlink(path)
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  if fd < 0 {
    return nil
  }

  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let pathBytes = Array(path.utf8CString)
  let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
  let copyLen = min(pathBytes.count, maxLen)
  _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
    ptr.withMemoryRebound(to: CChar.self, capacity: copyLen) { buf in
      pathBytes.withUnsafeBytes { bytes in
        memcpy(buf, bytes.baseAddress, copyLen)
      }
    }
  }

  let bindResult = withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
      Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  if bindResult != 0 {
    close(fd)
    return nil
  }

  _ = listen(fd, 16)
  _ = fcntl(fd, F_SETFL, O_NONBLOCK)

  if let pw = sudoInvokingUser() {
    let uid = pw.pointee.pw_uid
    let gid = pw.pointee.pw_gid
    _ = chown(path, uid, gid)
    _ = chmod(path, S_IRUSR | S_IWUSR)
  } else {
    _ = chmod(path, S_IRUSR | S_IWUSR)
  }

  let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
  source.setEventHandler {
    while true {
      var addr = sockaddr()
      var len: socklen_t = socklen_t(MemoryLayout<sockaddr>.size)
      let client = accept(fd, &addr, &len)
      if client < 0 {
        if errno == EWOULDBLOCK || errno == EAGAIN {
          break
        }
        break
      }
      publisher.addClient(client)
    }
  }
  source.setCancelHandler {
    close(fd)
    _ = unlink(path)
  }
  source.resume()
  return source
}

final class ActiveAppState {
  private let queue = DispatchQueue(label: "gehenna.active-app.state")
  private var bundleId: String? = nil

  func get() -> String? {
    queue.sync { bundleId }
  }

  func set(_ value: String?) {
    queue.sync { bundleId = value }
  }
}

public struct ActiveAppMessage: Codable {
  public let bundleId: String

  public init(bundleId: String) {
    self.bundleId = bundleId
  }
}

public struct DaemonControlRequest: Codable {
  public let command: String
  public let staticColorHex: String?
  public let brightness: Int?
  public let layer: Int?
  public let effect: String?
  public let effectColorHex1: String?
  public let effectColorHex2: String?
  public let effectSpeed: Int?
  public let readback: Bool?

  public init(
    command: String,
    staticColorHex: String?,
    brightness: Int?,
    layer: Int?,
    effect: String?,
    effectColorHex1: String?,
    effectColorHex2: String?,
    effectSpeed: Int?,
    readback: Bool?
  ) {
    self.command = command
    self.staticColorHex = staticColorHex
    self.brightness = brightness
    self.layer = layer
    self.effect = effect
    self.effectColorHex1 = effectColorHex1
    self.effectColorHex2 = effectColorHex2
    self.effectSpeed = effectSpeed
    self.readback = readback
  }
}

public struct DaemonControlResponse: Codable {
  public let ok: Bool
  public let message: String
  public let readbackHex: String?

  public init(ok: Bool, message: String, readbackHex: String?) {
    self.ok = ok
    self.message = message
    self.readbackHex = readbackHex
  }
}

public func activeAppSocketPath(
  uid: uid_t = getuid(),
  sudoUser: String? = ProcessInfo.processInfo.environment["SUDO_USER"]
) -> String {
  if let pw = sudoInvokingUser(uid: uid, sudoUser: sudoUser) {
    let resolvedUid = pw.pointee.pw_uid
    return "/var/tmp/gehenna-active-app-\(resolvedUid).sock"
  }
  return "/var/tmp/gehenna-active-app-\(uid).sock"
}

func startActiveAppServer(
  state: ActiveAppState,
  onUpdate: @escaping (String?) -> Void
) -> DispatchSourceRead? {
  let path = activeAppSocketPath()
  _ = unlink(path)
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  if fd < 0 {
    return nil
  }

  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let pathBytes = Array(path.utf8CString)
  let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
  let copyLen = min(pathBytes.count, maxLen)
  _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
    ptr.withMemoryRebound(to: CChar.self, capacity: copyLen) { buf in
      pathBytes.withUnsafeBytes { bytes in
        memcpy(buf, bytes.baseAddress, copyLen)
      }
    }
  }

  let bindResult = withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
      Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  if bindResult != 0 {
    close(fd)
    return nil
  }

  _ = listen(fd, 8)
  _ = fcntl(fd, F_SETFL, O_NONBLOCK)

  if let pw = sudoInvokingUser() {
    let uid = pw.pointee.pw_uid
    let gid = pw.pointee.pw_gid
    _ = chown(path, uid, gid)
    _ = chmod(path, S_IRUSR | S_IWUSR)
  } else {
    _ = chmod(path, S_IRUSR | S_IWUSR)
  }

  let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInteractive))
  source.setEventHandler {
    while true {
      var addr = sockaddr()
      var len: socklen_t = socklen_t(MemoryLayout<sockaddr>.size)
      let client = accept(fd, &addr, &len)
      if client < 0 {
        if errno == EWOULDBLOCK || errno == EAGAIN {
          break
        }
        break
      }
      let data = readClientMessage(client)
      close(client)
      if let message = try? JSONDecoder().decode(ActiveAppMessage.self, from: data) {
        state.set(message.bundleId)
        onUpdate(message.bundleId)
      }
    }
  }
  source.setCancelHandler {
    close(fd)
    _ = unlink(path)
  }
  source.resume()
  return source
}

public func controlSocketPath(
  uid: uid_t = getuid(),
  sudoUser: String? = ProcessInfo.processInfo.environment["SUDO_USER"]
) -> String {
  if let pw = sudoInvokingUser(uid: uid, sudoUser: sudoUser) {
    let resolvedUid = pw.pointee.pw_uid
    return "/var/tmp/gehenna-control-\(resolvedUid).sock"
  }
  return "/var/tmp/gehenna-control-\(uid).sock"
}

func startControlServer(
  handler: @escaping (DaemonControlRequest) -> DaemonControlResponse
) -> DispatchSourceRead? {
  let path = controlSocketPath()
  _ = unlink(path)
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  if fd < 0 {
    return nil
  }

  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let pathBytes = Array(path.utf8CString)
  let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
  let copyLen = min(pathBytes.count, maxLen)
  _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
    ptr.withMemoryRebound(to: CChar.self, capacity: copyLen) { buf in
      pathBytes.withUnsafeBytes { bytes in
        memcpy(buf, bytes.baseAddress, copyLen)
      }
    }
  }

  let bindResult = withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
      Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  if bindResult != 0 {
    close(fd)
    return nil
  }

  _ = listen(fd, 8)
  _ = fcntl(fd, F_SETFL, O_NONBLOCK)

  if let pw = sudoInvokingUser() {
    let uid = pw.pointee.pw_uid
    let gid = pw.pointee.pw_gid
    _ = chown(path, uid, gid)
    _ = chmod(path, S_IRUSR | S_IWUSR)
  } else {
    _ = chmod(path, S_IRUSR | S_IWUSR)
  }

  let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInteractive))
  source.setEventHandler {
    while true {
      var addr = sockaddr()
      var len: socklen_t = socklen_t(MemoryLayout<sockaddr>.size)
      let client = accept(fd, &addr, &len)
      if client < 0 {
        if errno == EWOULDBLOCK || errno == EAGAIN {
          break
        }
        break
      }

      // Accepted sockets inherit nonblocking behavior from the listener on some systems.
      // Switch client to blocking so we can reliably read the full JSON request.
      _ = fcntl(client, F_SETFL, 0)

      let data = readClientMessage(client)

      let response: DaemonControlResponse
      if let request = try? JSONDecoder().decode(DaemonControlRequest.self, from: data) {
        response = handler(request)
      } else {
        response = DaemonControlResponse(
          ok: false,
          message: "Invalid control payload.",
          readbackHex: nil
        )
      }

      if let payload = try? JSONEncoder().encode(response) {
        _ = payload.withUnsafeBytes { ptr in
          write(client, ptr.baseAddress, payload.count)
        }
      }

      close(client)
    }
  }
  source.setCancelHandler {
    close(fd)
    _ = unlink(path)
  }
  source.resume()
  return source
}

func readClientMessage(_ client: Int32) -> Data {
  let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 4096)
  while true {
    let now = DispatchTime.now().uptimeNanoseconds
    guard now < deadline else { return data }
    var descriptor = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
    let ready = poll(&descriptor, 1, Int32((deadline - now + 999_999) / 1_000_000))
    if ready < 0 && errno == EINTR {
      continue
    }
    guard ready > 0 else { return data }
    let count = read(client, &buffer, buffer.count)
    if count > 0 {
      data.append(buffer, count: count)
    } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
      return data
    }
  }
}

public func resolveProfile(config: ProfilesConfig?, bundleId: String?) -> LayeredProfile? {
  guard let config else { return nil }
  if let bundleId,
     let perApp = config.profiles.first(where: { $0.perAppBundleId == bundleId }) {
    return perApp
  }
  if let activeId = config.activeProfileId,
     let active = config.profiles.first(where: { $0.id == activeId }),
     active.perAppBundleId == nil {
    return active
  }
  if let fallback = config.profiles.first(where: { $0.name.lowercased() == "default" }) {
    return fallback
  }
  return config.profiles.first
}

func loadMapping(config: DaemonConfig) throws -> DeviceMapping {
  if let mappingPath = config.mappingPath {
    return try JSONConfigLoader.load(DeviceMapping.self, from: URL(fileURLWithPath: mappingPath), kind: "Mapping")
  }
  if let url = defaultMappingURL() {
    return try JSONConfigLoader.load(DeviceMapping.self, from: url, kind: "Mapping")
  }

  throw ConfigFileError.fileNotFound(kind: "Mapping")
}

func loadProfiles(config: DaemonConfig) throws -> ProfilesConfig {
  if let profilesPath = config.profilesPath {
    return try JSONConfigLoader.load(ProfilesConfig.self, from: URL(fileURLWithPath: profilesPath), kind: "Profiles")
  }
  if let url = defaultProfilesURL() {
    return try JSONConfigLoader.load(ProfilesConfig.self, from: url, kind: "Profiles")
  }

  throw ConfigFileError.fileNotFound(kind: "Profiles")
}

func loadMacros(config: DaemonConfig) throws -> MacroLibrary {
  if let macrosPath = config.macrosPath {
    return try JSONConfigLoader.load(MacroLibrary.self, from: URL(fileURLWithPath: macrosPath), kind: "Macros")
  }
  if let url = defaultMacrosURL() {
    return try JSONConfigLoader.load(MacroLibrary.self, from: url, kind: "Macros")
  }

  return MacroLibrary(macros: [])
}

public func resolveAction(profile: LayeredProfile, layer: Int, inputId: String) -> Action? {
  if let action = profile.layers["\(layer)"]?[inputId] {
    return action
  }
  if layer != 1, let fallback = profile.layers["1"]?[inputId] {
    return fallback
  }
  return nil
}

public func keymapPopupActionDescription(
  profile: LayeredProfile?,
  layer: Int,
  inputId: String,
  macrosLookup: [UUID: Macro]
) -> String {
  guard let profile,
        let action = resolveAction(profile: profile, layer: layer, inputId: inputId) else {
    return "Unassigned"
  }
  switch action.type {
  case .disabled:
    return "Disabled"
  case .key:
    guard let keyCode = action.keyCode else {
      return "Unassigned"
    }
    let mods = (action.modifiers ?? []).map(\.rawValue).joined(separator: "+")
    if mods.isEmpty {
      return "Key \(keyCode)"
    }
    return "\(mods)+\(keyCode)"
  case .macro:
    guard let id = action.macroId, let macro = macrosLookup[id] else {
      return "Unassigned"
    }
    return macro.name
  case .scroll:
    guard inputId == "wheel.scroll" || inputId == "wheel.up" || inputId == "wheel.down" else {
      return "Unassigned"
    }
    let mult = action.scrollMultiplier ?? 1
    return "Scroll x\(mult)"
  }
}

struct HeldInputs {
  private(set) var dpad: Set<String> = []
  private var dpadMode: DPadMode = .fourWay
  private var actions: [String: Action] = [:]

  mutating func updateDpad(inputId: String, state: String, mode: DPadMode) -> DPadMode {
    if state == "pressed" {
      if dpad.isEmpty {
        dpadMode = mode
      }
      dpad.insert(inputId)
    } else if state == "released" {
      dpad.remove(inputId)
    }
    return dpadMode
  }

  mutating func action(inputId: String, state: String, current: Action?) -> Action? {
    if state == "released" {
      return actions.removeValue(forKey: inputId)
    }
    actions[inputId] = current
    return current
  }

  func heldAction(for inputId: String) -> Action? {
    actions[inputId]
  }

  mutating func releaseAll() -> [Action] {
    let released = actions.keys.sorted().compactMap { actions[$0] }
    actions.removeAll()
    dpad.removeAll()
    return released
  }
}

func modifier(forUsage usage: Int) -> HIDModifier? {
  switch usage {
  case 0xE0: return .leftControl
  case 0xE1: return .leftShift
  case 0xE2: return .leftAlt
  case 0xE3: return .leftGUI
  case 0xE4: return .rightControl
  case 0xE5: return .rightShift
  case 0xE6: return .rightAlt
  case 0xE7: return .rightGUI
  default: return nil
  }
}

func mergedModifiers(_ actionModifiers: [HIDModifier]?, with held: [HIDModifier]) -> [HIDModifier]? {
  guard !held.isEmpty else {
    return actionModifiers
  }
  var combined = Set(actionModifiers ?? [])
  combined.formUnion(held)
  return normalizedModifiers(Array(combined))
}

func cgFlags(from modifiers: [HIDModifier]?) -> CGEventFlags {
  var flags: CGEventFlags = []
  for modifier in modifiers ?? [] {
    switch modifier {
    case .leftControl, .rightControl:
      flags.insert(.maskControl)
    case .leftShift, .rightShift:
      flags.insert(.maskShift)
    case .leftAlt, .rightAlt:
      flags.insert(.maskAlternate)
    case .leftGUI, .rightGUI:
      flags.insert(.maskCommand)
    }
  }
  return flags
}

func cgFlags(forUsage usage: Int, modifiers: [HIDModifier]?, isDown: Bool) -> CGEventFlags {
  var flags = cgFlags(from: modifiers)
  if isDown, let keyModifier = modifier(forUsage: usage) {
    flags.formUnion(cgFlags(from: [keyModifier]))
  }
  return flags
}

final class HeldModifiersTracker: @unchecked Sendable {
  private let queue = DispatchQueue(label: "gehenna.held-modifiers")
  private var entries: [String: HIDModifier] = [:]

  func set(inputId: String, modifier: HIDModifier) {
    queue.sync {
      entries[inputId] = modifier
    }
  }

  func remove(inputId: String) {
    queue.sync {
      _ = entries.removeValue(forKey: inputId)
    }
  }

  func removeAll() {
    queue.sync {
      entries.removeAll()
    }
  }

  func activeModifiers(excluding inputId: String? = nil) -> [HIDModifier] {
    queue.sync {
      let values = entries.compactMap { key, value in
        key == inputId ? nil : value
      }
      return normalizedModifiers(Array(Set(values)))
    }
  }
}

protocol EventInjecting: AnyObject, Sendable {
  func sendKey(usage: Int, modifiers: [HIDModifier]?, isDown: Bool)
  func sendKeyRepeat(usage: Int, modifiers: [HIDModifier]?)
  func sendKeyPress(usage: Int, modifiers: [HIDModifier]?)
  func sendScroll(delta: Int)
  func sendScroll(delta: Int, modifiers: [HIDModifier]?)
}

extension EventInjecting {
  func sendScroll(delta: Int, modifiers: [HIDModifier]?) {
    sendScroll(delta: delta)
  }
}

final class EventInjector: EventInjecting, @unchecked Sendable {
  static let sourceTag: Int64 = 0x4745484E
  private let source = CGEventSource(stateID: .hidSystemState)

  func sendKey(usage: Int, modifiers: [HIDModifier]?, isDown: Bool) {
    postKey(usage: usage, modifiers: modifiers, isDown: isDown, isRepeat: false)
  }

  func sendKeyRepeat(usage: Int, modifiers: [HIDModifier]?) {
    postKey(usage: usage, modifiers: modifiers, isDown: true, isRepeat: true)
  }

  private func postKey(usage: Int, modifiers: [HIDModifier]?, isDown: Bool, isRepeat: Bool) {
    guard let keyCode = HIDKeyMap.keyCode(forUsage: usage) else {
      print("[inject] Unknown HID usage \(usage)")
      return
    }

    guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: isDown) else {
      return
    }

    event.flags = cgFlags(forUsage: usage, modifiers: modifiers, isDown: isDown)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    event.setIntegerValueField(.eventSourceUserData, value: EventInjector.sourceTag)
    event.post(tap: .cghidEventTap)
  }

  func sendKeyPress(usage: Int, modifiers: [HIDModifier]?) {
    sendKey(usage: usage, modifiers: modifiers, isDown: true)
    sendKey(usage: usage, modifiers: modifiers, isDown: false)
  }

  func sendScroll(delta: Int) {
    sendScroll(delta: delta, modifiers: nil)
  }

  func sendScroll(delta: Int, modifiers: [HIDModifier]?) {
    let isNatural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    guard let event = CGEvent(
      scrollWheelEvent2Source: source,
      units: .line,
      wheelCount: 1,
      wheel1: Int32(isNatural ? -delta : delta),
      wheel2: 0,
      wheel3: 0
    ) else {
      return
    }
    let flags = cgFlags(from: modifiers)
    if !flags.isEmpty {
      event.flags = flags
    }
    event.setIntegerValueField(.eventSourceUserData, value: EventInjector.sourceTag)
    event.post(tap: .cghidEventTap)
  }
}

final class MacroRunner: @unchecked Sendable {
  private struct HeldKey: Hashable {
    let usage: Int
    let modifiers: [HIDModifier]
  }

  private let injector: EventInjecting
  private let queue: DispatchQueue
  let heldModifiers: HeldModifiersTracker
  private let stateQueue = DispatchQueue(label: "gehenna.macro-runner.state")
  private var activeTimers: [UUID: DispatchSourceTimer] = [:]
  private var heldKeyCounts: [HeldKey: Int] = [:]
  private var generation: UInt64 = 0

  init(
    injector: EventInjecting,
    queue: DispatchQueue = .main,
    heldModifiers: HeldModifiersTracker = HeldModifiersTracker()
  ) {
    self.injector = injector
    self.queue = queue
    self.heldModifiers = heldModifiers
  }

  private func emitStep(usage: Int, modifiers: [HIDModifier]?, isDown: Bool, expectedGeneration: UInt64) {
    let effectiveModifiers = mergedModifiers(modifiers, with: heldModifiers.activeModifiers())
    let key = HeldKey(usage: usage, modifiers: normalizedModifiers(effectiveModifiers))
    let shouldSend = stateQueue.sync { () -> Bool in
      guard generation == expectedGeneration else {
        return false
      }
      if isDown {
        heldKeyCounts[key, default: 0] += 1
      } else if let count = heldKeyCounts[key] {
        if count <= 1 {
          heldKeyCounts.removeValue(forKey: key)
        } else {
          heldKeyCounts[key] = count - 1
        }
      } else if let matching = heldKeyCounts.keys.first(where: { $0.usage == usage }) {
        if let count = heldKeyCounts[matching], count <= 1 {
          heldKeyCounts.removeValue(forKey: matching)
        } else if let count = heldKeyCounts[matching] {
          heldKeyCounts[matching] = count - 1
        }
      }
      return true
    }
    guard shouldSend else {
      return
    }
    injector.sendKey(usage: usage, modifiers: effectiveModifiers, isDown: isDown)
  }

  func run(_ macro: Macro) {
    let start = DispatchTime.now()
    let runGeneration = stateQueue.sync { generation }
    let timeline = Self.timeline(for: macro)
    let immediate = timeline.prefix { $0.offsetMs == 0 }
    for step in immediate {
      queue.async { [self] in
        self.emitStep(
          usage: step.keyCode,
          modifiers: step.modifiers,
          isDown: step.isDown,
          expectedGeneration: runGeneration
        )
      }
    }

    var next = immediate.count
    guard next < timeline.count else {
      return
    }
    let timerId = UUID()
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
    stateQueue.sync {
      activeTimers[timerId] = timer
    }
    timer.setEventHandler { [self] in
      let isActive = stateQueue.sync {
        generation == runGeneration && activeTimers[timerId] != nil
      }
      guard isActive else {
        return
      }
      while next < timeline.count, start + .milliseconds(timeline[next].offsetMs) <= .now() {
        let step = timeline[next]
        self.emitStep(
          usage: step.keyCode,
          modifiers: step.modifiers,
          isDown: step.isDown,
          expectedGeneration: runGeneration
        )
        next += 1
      }
      if next < timeline.count {
        timer.schedule(deadline: start + .milliseconds(timeline[next].offsetMs), leeway: .nanoseconds(0))
      } else {
        stateQueue.sync {
          _ = activeTimers.removeValue(forKey: timerId)
        }
        timer.cancel()
      }
    }
    timer.schedule(deadline: start + .milliseconds(timeline[next].offsetMs), leeway: .nanoseconds(0))
    timer.resume()
  }

  func stopAll() {
    let (timers, remaining) = stateQueue.sync { () -> ([DispatchSourceTimer], [HeldKey]) in
      generation &+= 1
      let timers = Array(activeTimers.values)
      activeTimers.removeAll()
      let remaining = Array(heldKeyCounts.keys).sorted { lhs, rhs in
        if lhs.usage != rhs.usage {
          return lhs.usage < rhs.usage
        }
        return lhs.modifiers.map(\.rawValue).joined() < rhs.modifiers.map(\.rawValue).joined()
      }
      heldKeyCounts.removeAll()
      return (timers, remaining)
    }
    for timer in timers {
      timer.cancel()
    }
    for key in remaining {
      injector.sendKey(
        usage: key.usage,
        modifiers: key.modifiers.isEmpty ? nil : key.modifiers,
        isDown: false
      )
    }
  }

  static func timeline(
    for macro: Macro
  ) -> [(offsetMs: Int, keyCode: Int, modifiers: [HIDModifier]?, isDown: Bool)] {
    var timeline: [(offsetMs: Int, keyCode: Int, modifiers: [HIDModifier]?, isDown: Bool)] = []
    var offsetMs = 0
    for step in macro.steps {
      switch step.type {
      case .delay:
        offsetMs += max(0, step.delayMs ?? 0)
      case .keyDown, .keyUp:
        guard let keyCode = step.keyCode else {
          continue
        }
        timeline.append((offsetMs, keyCode, step.modifiers, step.type == .keyDown))
      }
    }
    return timeline
  }
}

final class ActionDispatcher {
  private static let capsLockUsage = 0x39
  private let injector: EventInjecting
  private let macroRunner: MacroRunner
  private let injectOnRelease: Bool
  private let heldModifiers: HeldModifiersTracker
  private let keyRepeater: KeyRepeater
  private var heldInputs = HeldInputs()
  private var lastDpadEffective: String?
  private var pressedValueButtons: Set<String> = []

  init(
    injector: EventInjecting,
    macroRunner: MacroRunner,
    injectOnRelease: Bool = true,
    keyRepeater: KeyRepeater = KeyRepeater()
  ) {
    self.injector = injector
    self.keyRepeater = keyRepeater
    self.macroRunner = macroRunner
    self.injectOnRelease = injectOnRelease
    self.heldModifiers = macroRunner.heldModifiers
  }

  private func effectiveDpadInput() -> String? {
    let up = heldInputs.dpad.contains("dpad.up")
    let down = heldInputs.dpad.contains("dpad.down")
    let left = heldInputs.dpad.contains("dpad.left")
    let right = heldInputs.dpad.contains("dpad.right")
    if up && left { return "dpad.up_left" }
    if up && right { return "dpad.up_right" }
    if down && left { return "dpad.down_left" }
    if down && right { return "dpad.down_right" }
    if up { return "dpad.up" }
    if down { return "dpad.down" }
    if left { return "dpad.left" }
    if right { return "dpad.right" }
    return nil
  }

  func executeAction(
    inputId: String,
    state: String,
    layer: Int,
    profile: LayeredProfile?,
    macroLookup: [UUID: Macro]
  ) {
    let current = profile.flatMap { resolveAction(profile: $0, layer: layer, inputId: inputId) }
    if state == "released" {
      keyRepeater.stop(inputId: inputId)
    }
    if state == "pressed",
       let previous = heldInputs.heldAction(for: inputId),
       previous != current {
      heldModifiers.remove(inputId: inputId)
      if previous.type == .key,
         injectOnRelease,
         let previousKeyCode = previous.keyCode {
        let active = heldModifiers.activeModifiers(excluding: inputId)
        injector.sendKey(
          usage: previousKeyCode,
          modifiers: mergedModifiers(previous.modifiers, with: active),
          isDown: false
        )
      }
    }

    guard let action = heldInputs.action(inputId: inputId, state: state, current: current) else {
      if state == "released" {
        heldModifiers.remove(inputId: inputId)
      }
      return
    }

    if state == "released" {
      heldModifiers.remove(inputId: inputId)
    }

    switch action.type {
    case .disabled:
      return
    case .key:
      let isDown = state == "pressed"
      guard let keyCode = action.keyCode else {
        return
      }
      let effectiveModifiers = mergedModifiers(
        action.modifiers,
        with: heldModifiers.activeModifiers(excluding: inputId)
      )
      if isDown || injectOnRelease {
        injector.sendKey(usage: keyCode, modifiers: effectiveModifiers, isDown: isDown)
      }
      if isDown, let keyModifier = modifier(forUsage: keyCode) {
        heldModifiers.set(inputId: inputId, modifier: keyModifier)
      } else if isDown, keyCode == Self.capsLockUsage {
        keyRepeater.stop()
      } else if isDown {
        keyRepeater.start(inputId: inputId) { [injector, heldModifiers] in
          injector.sendKeyRepeat(
            usage: keyCode,
            modifiers: mergedModifiers(action.modifiers, with: heldModifiers.activeModifiers())
          )
        }
      }
    case .macro:
      guard state == "pressed" else {
        return
      }
      keyRepeater.stop()
      guard let macroId = action.macroId, let macro = macroLookup[macroId] else {
        return
      }
      macroRunner.run(macro)
    case .scroll:
      return
    }
  }

  private func handleDpad(
    inputId: String,
    state: String,
    mode: DPadMode,
    layer: Int,
    profile: LayeredProfile?,
    macroLookup: [UUID: Macro]
  ) -> Bool {
    let baseIds: Set<String> = ["dpad.up", "dpad.down", "dpad.left", "dpad.right"]
    guard baseIds.contains(inputId) else { return false }
    if heldInputs.updateDpad(inputId: inputId, state: state, mode: mode) == .fourWay {
      return false
    }
    let effective = effectiveDpadInput()
    if effective != lastDpadEffective {
      if let prev = lastDpadEffective {
        executeAction(inputId: prev, state: "released", layer: layer, profile: profile, macroLookup: macroLookup)
      }
      if let next = effective {
        executeAction(inputId: next, state: "pressed", layer: layer, profile: profile, macroLookup: macroLookup)
      }
      lastDpadEffective = effective
    }
    return true
  }

  func handleAction(
    inputId: String,
    state: String,
    layer: Int,
    profile: LayeredProfile?,
    macroLookup: [UUID: Macro]
  ) {
    let dpadMode = profile?.dpadMode ?? .fourWay
    if handleDpad(inputId: inputId, state: state, mode: dpadMode, layer: layer, profile: profile, macroLookup: macroLookup) {
      return
    }
    executeAction(inputId: inputId, state: state, layer: layer, profile: profile, macroLookup: macroLookup)
  }

  func handleAxisAction(
    inputId: String,
    value: Int,
    layer: Int,
    profile: LayeredProfile?,
    macroLookup: [UUID: Macro],
    scrollsNatively: Bool = false
  ) {
    guard let profile else {
      return
    }
    let active = heldModifiers.activeModifiers()
    let directionId: String?
    if inputId == "wheel.scroll" {
      if value > 0 {
        directionId = "wheel.up"
      } else if value < 0 {
        directionId = "wheel.down"
      } else {
        directionId = nil
      }
    } else {
      directionId = nil
    }

    if let dir = directionId,
       let dirAction = resolveAction(profile: profile, layer: layer, inputId: dir),
       dirAction.type != .disabled {
      switch dirAction.type {
      case .disabled:
        return
      case .key:
        guard let keyCode = dirAction.keyCode else { return }
        injector.sendKeyPress(usage: keyCode, modifiers: mergedModifiers(dirAction.modifiers, with: active))
      case .macro:
        guard let macroId = dirAction.macroId, let macro = macroLookup[macroId] else { return }
        macroRunner.run(macro)
      case .scroll:
        let multiplier = dirAction.scrollMultiplier ?? 1
        if scrollsNatively && multiplier == 1 {
          return
        }
        injector.sendScroll(delta: value * multiplier, modifiers: active.isEmpty ? nil : active)
      }
      return
    }

    guard let action = resolveAction(profile: profile, layer: layer, inputId: inputId) else {
      return
    }

    switch action.type {
    case .disabled:
      return
    case .key:
      guard let keyCode = action.keyCode else { return }
      injector.sendKeyPress(usage: keyCode, modifiers: mergedModifiers(action.modifiers, with: active))
    case .macro:
      guard let macroId = action.macroId, let macro = macroLookup[macroId] else { return }
      macroRunner.run(macro)
    case .scroll:
      let multiplier = action.scrollMultiplier ?? 1
      if scrollsNatively && multiplier == 1 {
        return
      }
      injector.sendScroll(delta: value * multiplier, modifiers: active.isEmpty ? nil : active)
    }
  }

  @discardableResult
  func handleValueInput(
    inputId: String,
    kind: InputKind,
    value: Int,
    layer: Int,
    profile: LayeredProfile?,
    macroLookup: [UUID: Macro],
    enableOutput: Bool = true,
    scrollsNatively: Bool = false
  ) -> String? {
    switch kind {
    case .button:
      if value != 0 {
        guard pressedValueButtons.insert(inputId).inserted else {
          return nil
        }
        if enableOutput {
          handleAction(
            inputId: inputId,
            state: "pressed",
            layer: layer,
            profile: profile,
            macroLookup: macroLookup
          )
        }
        return "pressed"
      } else {
        guard pressedValueButtons.remove(inputId) != nil else {
          return nil
        }
        if enableOutput {
          handleAction(
            inputId: inputId,
            state: "released",
            layer: layer,
            profile: profile,
            macroLookup: macroLookup
          )
        }
        return "released"
      }
    case .axis:
      guard value != 0 else {
        return nil
      }
      if enableOutput {
        handleAxisAction(
          inputId: inputId,
          value: value,
          layer: layer,
          profile: profile,
          macroLookup: macroLookup,
          scrollsNatively: scrollsNatively
        )
      }
      return "axis"
    }
  }

  func stopKeyRepeat() {
    keyRepeater.stop()
  }

  func releaseAll() {
    keyRepeater.stop()
    let held = heldInputs.releaseAll()
    heldModifiers.removeAll()
    lastDpadEffective = nil
    pressedValueButtons.removeAll()
    if injectOnRelease {
      for action in held where action.type == .key {
        guard let keyCode = action.keyCode else {
          continue
        }
        injector.sendKey(usage: keyCode, modifiers: action.modifiers, isDown: false)
      }
    }
    macroRunner.stopAll()
  }
}

struct DeviceConnectionEvent: Equatable {
  let connected: Bool
  let becameConnected: Bool
  let becameDisconnected: Bool
  let shouldReopenListeners: Bool
  let shouldReleaseHeldKeys: Bool
}

struct DeviceConnectionTracker<ID: Hashable> {
  private(set) var attachedIds: [ID] = []

  var isConnected: Bool {
    !attachedIds.isEmpty
  }

  mutating func deviceMatched(_ id: ID) -> DeviceConnectionEvent? {
    if attachedIds.contains(id) {
      return nil
    }
    let wasConnected = isConnected
    attachedIds.append(id)
    return DeviceConnectionEvent(
      connected: true,
      becameConnected: !wasConnected,
      becameDisconnected: false,
      shouldReopenListeners: true,
      shouldReleaseHeldKeys: false
    )
  }

  mutating func deviceRemoved(_ id: ID) -> DeviceConnectionEvent? {
    guard let index = attachedIds.firstIndex(of: id) else {
      return nil
    }
    attachedIds.remove(at: index)
    let nowConnected = isConnected
    return DeviceConnectionEvent(
      connected: nowConnected,
      becameConnected: false,
      becameDisconnected: !nowConnected,
      shouldReopenListeners: nowConnected,
      shouldReleaseHeldKeys: true
    )
  }
}

struct LayerHoldState: Equatable {
  private(set) var currentLayer = 1
  private(set) var isHolding = false
  private(set) var usedAsModifier = false
  private(set) var popupTriggered = false

  var effectiveLayer: Int {
    isHolding ? (currentLayer % 3 + 1) : currentLayer
  }

  mutating func beginHold() {
    isHolding = true
    usedAsModifier = false
    popupTriggered = false
  }

  mutating func recordInput(state: String) {
    if isHolding && (state == "pressed" || state == "axis") {
      usedAsModifier = true
    }
  }

  mutating func triggerPopup() -> Bool {
    guard isHolding && !popupTriggered else {
      return false
    }
    popupTriggered = true
    return true
  }

  mutating func endHold() -> (toggled: Bool, dismissedPopup: Bool) {
    isHolding = false
    let dismissedPopup = popupTriggered
    var toggled = false
    if !popupTriggered && !usedAsModifier {
      currentLayer = currentLayer % 3 + 1
      toggled = true
    }
    usedAsModifier = false
    popupTriggered = false
    return (toggled: toggled, dismissedPopup: dismissedPopup)
  }

  mutating func resetHold() {
    isHolding = false
    usedAsModifier = false
    popupTriggered = false
  }
}

struct InputListenerPlan: Equatable {
  let interface: Int
  let hasAxis: Bool
  let hasKeys: Bool

  var listenerCount: Int {
    (hasAxis ? 1 : 0) + (hasKeys ? 1 : 0)
  }
}

func planInputListeners(
  mapping: DeviceMapping,
  availableInterfaces: Set<Int>
) -> [InputListenerPlan] {
  let usedInterfaces = Set(mapping.inputs.values.map { $0.hid.interface })
  return usedInterfaces.sorted().compactMap { interfaceIndex in
    guard availableInterfaces.contains(interfaceIndex) else {
      return nil
    }
    let hasAxis = mapping.inputs.values.contains {
      $0.hid.interface == interfaceIndex && $0.kind == .axis
    }
    let hasKeys = mapping.inputs.values.contains {
      $0.hid.interface == interfaceIndex && $0.kind == .button && $0.hid.usagePage == 7
    }
    guard hasAxis || hasKeys else {
      return nil
    }
    return InputListenerPlan(interface: interfaceIndex, hasAxis: hasAxis, hasKeys: hasKeys)
  }
}

func buildLookup(mapping: DeviceMapping) -> [InputKey: String] {
  var lookup: [InputKey: String] = [:]
  for (inputId, def) in mapping.inputs {
    let key = InputKey(
      interface: def.hid.interface,
      usagePage: def.hid.usagePage,
      usage: def.hid.usage,
      modifiers: normalizedModifiers(def.hid.modifiers)
    )
    lookup[key] = inputId
  }
  return lookup
}

func unmappedValueLogLine(interface: Int, event: HIDValueEvent) -> String? {
  guard event.elementType == "Input_Button" else {
    return nil
  }
  return "[unmapped] interface=\(interface) page=\(event.usagePage) usage=\(event.usage) value=\(event.intValue)"
}

func startDaemon(mapping: DeviceMapping, profiles: ProfilesConfig?, macros: MacroLibrary, config: DaemonConfig) throws {
  guard let instanceLock = SingleInstanceLock.acquire(waitingUpTo: 2) else {
    throw DaemonError.alreadyRunning
  }
  defer {
    instanceLock.release()
  }

  let lookup = buildLookup(mapping: mapping)
  let match = HIDMatch(vendorId: mapping.device.vendorId, productId: mapping.device.productId)
  let deviceMonitor = HIDDeviceMonitor(match: match)

  var layerState = LayerHoldState()

  let usedInterfaces = Set(mapping.inputs.values.map { $0.hid.interface })
  var listeners: [AnyObject] = []
  var activeDevices: [HIDDevice] = []
  var connectionTracker = DeviceConnectionTracker<UInt>()
  var inputListeners: [HIDInputListener] = []
  var valueListeners: [HIDValueListener] = []
  var openedLightingDeviceKeys: Set<String> = []
  var previousKeys: [Int: Set<InputKey>] = [:]
  var previousModifiers: [Int: Set<HIDModifier>] = [:]
  // currentLayer/layerHoldActive initialized above for status reporting.
  let injector = EventInjector()
  let macroRunner = MacroRunner(injector: injector)
  let dispatcher = ActionDispatcher(
    injector: injector,
    macroRunner: macroRunner,
    injectOnRelease: config.injectOnRelease
  )
  let macroLookup = macros.lookupById()
  let runtime = RuntimeState(profilesConfig: profiles, macroLookup: macroLookup)
  let canPostEvents = CGPreflightPostEventAccess()
  let enableOutput = config.enableOutput && profiles != nil && canPostEvents
  let blocksNativeKeys = enableOutput && config.blockNativeKeys
  let keyBlocker = NativeKeyBlocker(vendorId: mapping.device.vendorId, productId: mapping.device.productId)
  defer {
    keyBlocker.stop()
  }
  if !blocksNativeKeys {
    keyBlocker.unblock()
  }
  var nativeKeysBlocked = false
  var reportedKeyBlockFailure = false
  var keyBlockTimers: [CFRunLoopTimer] = []
  var keysSeized = false
  var wheelSeized = false
  let daemonRunLoop = CFRunLoopGetCurrent()
  let seizesDevice = config.seize && enableOutput == config.enableOutput
  let openOptions = seizesDevice
    ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
    : IOOptionBits(kIOHIDOptionsTypeNone)
  var lastBundleId: String? = nil
  let activeAppState = ActiveAppState()
  let statusPublisher = StatusPublisher()
  var keymapPopupToken = 0
  var layerHoldTimer: DispatchSourceTimer?
  var keymapPopupVisible = false
  let lightingChannel = LightingChannel(logInputEvents: config.logInputEvents)
  var lightingTimer: CFRunLoopTimer?

  if config.enableOutput && profiles == nil {
    print("Output enabled but no profiles loaded. Output will remain disabled.")
  }
  if config.enableOutput && !canPostEvents {
    print("Accessibility permission is missing, so nothing will be remapped. Grant it, then restart the daemon.")
  }

  func performOnDaemonRunLoop(_ work: @escaping () -> Void) {
    CFRunLoopPerformBlock(daemonRunLoop, CFRunLoopMode.commonModes.rawValue, work)
    CFRunLoopWakeUp(daemonRunLoop)
  }

  func publishStatus(lastEvent: String?) {
    let (profilesConfig, _) = runtime.snapshot()
    let bundleId = activeAppState.get()
    let profile = resolveProfile(config: profilesConfig, bundleId: bundleId)
    lastBundleId = bundleId
    let status = DaemonStatus(
      pid: Int(getpid()),
      deviceName: mapping.device.name,
      connected: connectionTracker.isConnected,
      layer: layerState.currentLayer,
      layerModifier: layerState.isHolding,
      profileName: profile?.name,
      bundleId: bundleId,
      lastEvent: lastEvent,
      keymapPopupToken: keymapPopupToken == 0 ? nil : keymapPopupToken,
      keymapPopupVisible: keymapPopupVisible,
      updatedAt: ISO8601DateFormatter().string(from: Date())
    )
    statusPublisher.publish(status)
  }

  if let server = startActiveAppServer(state: activeAppState, onUpdate: { newBundleId in
    performOnDaemonRunLoop {
      if newBundleId != lastBundleId {
        dispatcher.stopKeyRepeat()
        publishStatus(lastEvent: "app switched")
      }
    }
  }) {
    listeners.append(server)
  }
  if let statusServer = startStatusServer(publisher: statusPublisher) {
    listeners.append(statusServer)
  }

  func remapsKeys() -> Bool {
    enableOutput && (!blocksNativeKeys || keysSeized || nativeKeysBlocked)
  }

  func updateNativeKeyBlock(reportsFailure: Bool) {
    let wasBlocked = nativeKeysBlocked
    nativeKeysBlocked = keyBlocker.block()
    if nativeKeysBlocked {
      reportedKeyBlockFailure = false
    }
    if nativeKeysBlocked && !wasBlocked {
      print("The keypad's own keystrokes are blocked.")
    }
    if wasBlocked && !nativeKeysBlocked {
      dispatcher.releaseAll()
    }
    if reportsFailure && !remapsKeys() && !reportedKeyBlockFailure {
      reportedKeyBlockFailure = true
      print("Could not block the keypad's own keystrokes, so its keys are not remapped. Still trying.")
      publishStatus(lastEvent: "keys not remapped: could not block the keypad's own keystrokes")
    }
  }

  func startNativeKeyBlock() {
    guard blocksNativeKeys else {
      return
    }
    stopKeyBlockTimers()
    updateNativeKeyBlock(reportsFailure: false)
    keyBlockTimers = [0.1, 0.25, 0.5, 1].map { delay in
      CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { _ in
        updateNativeKeyBlock(reportsFailure: false)
      }
    }
    keyBlockTimers.append(
      CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 2, 2, 0, 0) { _ in
        updateNativeKeyBlock(reportsFailure: true)
      }
    )
    for timer in keyBlockTimers {
      CFRunLoopAddTimer(daemonRunLoop, timer, .commonModes)
    }
  }

  func stopKeyBlockTimers() {
    for timer in keyBlockTimers {
      CFRunLoopTimerInvalidate(timer)
    }
    keyBlockTimers.removeAll()
  }

  func emit(_ event: InputEvent) {
    if config.logInputEvents {
      if let value = event.value {
        print("[\(event.state)] \(event.inputId) value=\(value) layer=\(event.layer) mod=\(event.layerModifier)")
      } else {
        print("[\(event.state)] \(event.inputId) layer=\(event.layer) mod=\(event.layerModifier)")
      }
    }
    var suffix = event.value != nil ? " value=\(event.value ?? 0)" : ""
    if blocksNativeKeys && !remapsKeys() {
      suffix += " (keys not remapped)"
    }
    publishStatus(lastEvent: "\(event.inputId) \(event.state)\(suffix)")
  }

  func stopLightingTimer() {
    if let timer = lightingTimer {
      CFRunLoopTimerInvalidate(timer)
      lightingTimer = nil
    }
  }

  func scheduleConfiguredLighting() {
    guard config.enableLighting else {
      return
    }
    stopLightingTimer()
    let timer = CFRunLoopTimerCreateWithHandler(
      kCFAllocatorDefault,
      CFAbsoluteTimeGetCurrent() + 1,
      0,
      0,
      0
    ) { _ in
      lightingTimer = nil
      applyConfiguredLighting()
    }
    lightingTimer = timer
    CFRunLoopAddTimer(daemonRunLoop, timer, .commonModes)
  }

  func applyLayerLighting(_ layer: Int) {
    guard config.enableLighting else {
      return
    }
    let request = LightingRequest(
      bytes: TartarusProLightingProtocol.profileIndicatorReport(layer: layer),
      eventName: "layer=\(layer)"
    )
    lightingChannel.sendInBackground([request])
  }

  func lightingEffectPayload(
    effect: TartarusProLightingEffect,
    color1: TartarusProLightingColor?,
    color2: TartarusProLightingColor?,
    speed: Int?
  ) -> (packet: [UInt8], color1Hex: String, color2Hex: String, speed: UInt8) {
    let resolvedColor1 = color1 ?? TartarusProLightingColor(r: 0x00, g: 0xFF, b: 0x00)
    let resolvedColor2 = color2 ?? TartarusProLightingColor(r: 0x00, g: 0x00, b: 0xFF)
    let resolvedSpeed = UInt8(max(0, min(255, speed ?? 2)))
    let packet = TartarusProLightingProtocol.matrixEffectReport(
      effect: effect,
      primaryColor: resolvedColor1,
      secondaryColor: resolvedColor2,
      speed: resolvedSpeed
    )
    let color1Hex = String(format: "%02X%02X%02X", resolvedColor1.r, resolvedColor1.g, resolvedColor1.b)
    let color2Hex = String(format: "%02X%02X%02X", resolvedColor2.r, resolvedColor2.g, resolvedColor2.b)
    return (packet: packet, color1Hex: color1Hex, color2Hex: color2Hex, speed: resolvedSpeed)
  }

  func handleLightingControl(_ request: DaemonControlRequest) -> DaemonControlResponse {
    guard request.command == "lighting" else {
      return DaemonControlResponse(ok: false, message: "Unknown command '\(request.command)'.", readbackHex: nil)
    }
    guard config.enableLighting else {
      return DaemonControlResponse(ok: false, message: "Lighting is disabled in daemon config.", readbackHex: nil)
    }
    guard lightingChannel.hasTransports else {
      return DaemonControlResponse(ok: false, message: "No lighting interface is open.", readbackHex: nil)
    }

    var summary: [String] = []
    var readbackHex: String?

    if let brightness = request.brightness {
      guard (0...255).contains(brightness) else {
        return DaemonControlResponse(ok: false, message: "Invalid brightness \(brightness).", readbackHex: nil)
      }
      let packet = TartarusProLightingProtocol.brightnessReport(value: UInt8(brightness))
      guard let response = lightingChannel.sendAndWait(
        LightingRequest(bytes: packet, eventName: "control brightness=\(brightness)")
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to write brightness packet.", readbackHex: nil)
      }
      summary.append("brightness=\(brightness) status=\(response.first ?? 0)")
    }

    if let staticColorHex = request.staticColorHex {
      guard let color = TartarusProLightingColor.fromHexString(staticColorHex) else {
        return DaemonControlResponse(ok: false, message: "Invalid static color '\(staticColorHex)'.", readbackHex: nil)
      }
      let packet = TartarusProLightingProtocol.staticEffectReport(color: color)
      guard let response = lightingChannel.sendAndWait(
        LightingRequest(bytes: packet, eventName: "control static=\(staticColorHex)")
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to write static color packet.", readbackHex: nil)
      }
      summary.append(
        "static=\(String(format: "%02X%02X%02X", color.r, color.g, color.b)) status=\(response.first ?? 0)"
      )
    }

    if let layer = request.layer {
      guard (1...3).contains(layer) else {
        return DaemonControlResponse(ok: false, message: "Invalid layer \(layer).", readbackHex: nil)
      }
      let color = TartarusProLightingColor.layerIndicator(layer: layer)
      let packet = TartarusProLightingProtocol.profileIndicatorReport(layer: layer)
      guard let response = lightingChannel.sendAndWait(
        LightingRequest(bytes: packet, eventName: "control layer=\(layer)")
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to write layer indicator packet.", readbackHex: nil)
      }
      summary.append(
        "layer=\(layer) color=\(String(format: "%02X%02X%02X", color.r, color.g, color.b)) status=\(response.first ?? 0)"
      )
    }

    if let effectRaw = request.effect {
      guard let effect = TartarusProLightingEffect.fromString(effectRaw) else {
        return DaemonControlResponse(ok: false, message: "Invalid effect '\(effectRaw)'.", readbackHex: nil)
      }
      if let rawColor1 = request.effectColorHex1, TartarusProLightingColor.fromHexString(rawColor1) == nil {
        return DaemonControlResponse(ok: false, message: "Invalid effectColorHex1 '\(rawColor1)'.", readbackHex: nil)
      }
      if let rawColor2 = request.effectColorHex2, TartarusProLightingColor.fromHexString(rawColor2) == nil {
        return DaemonControlResponse(ok: false, message: "Invalid effectColorHex2 '\(rawColor2)'.", readbackHex: nil)
      }
      let color1 = request.effectColorHex1.flatMap { TartarusProLightingColor.fromHexString($0) }
      let color2 = request.effectColorHex2.flatMap { TartarusProLightingColor.fromHexString($0) }
      let payload = lightingEffectPayload(
        effect: effect,
        color1: color1,
        color2: color2,
        speed: request.effectSpeed
      )
      guard let response = lightingChannel.sendAndWait(
        LightingRequest(
          bytes: payload.packet,
          eventName: "control effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed)"
        )
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to write effect packet.", readbackHex: nil)
      }
      summary.append(
        "effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed) status=\(response.first ?? 0)"
      )
    }

    if request.readback == true {
      let packet = TartarusProLightingProtocol.getStaticEffectReport()
      guard let response = lightingChannel.sendAndWait(
        LightingRequest(bytes: packet, eventName: "control readback")
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to read back static color.", readbackHex: nil)
      }
      if let color = TartarusProLightingProtocol.parseStaticColor(from: response) {
        readbackHex = String(format: "%02X%02X%02X", color.r, color.g, color.b)
        summary.append("readback=\(readbackHex ?? "unknown") status=\(response.first ?? 0)")
      } else {
        summary.append("readback parse failed status=\(response.first ?? 0)")
      }
    }

    if summary.isEmpty {
      return DaemonControlResponse(
        ok: false,
        message: "No lighting fields supplied. Provide brightness, staticColorHex, layer, effect, or readback.",
        readbackHex: nil
      )
    }

    return DaemonControlResponse(ok: true, message: summary.joined(separator: " | "), readbackHex: readbackHex)
  }

  if let controlServer = startControlServer(handler: { request in
    handleLightingControl(request)
  }) {
    listeners.append(controlServer)
  }

  func effectiveLayer() -> Int {
    layerState.effectiveLayer
  }

  func handleAxisAction(inputId: String, value: Int) {
    let (profilesConfig, macroLookup) = runtime.snapshot()
    let bundleId = activeAppState.get()
    guard enableOutput else {
      return
    }
    let profile = resolveProfile(config: profilesConfig, bundleId: bundleId)
    dispatcher.handleAxisAction(
      inputId: inputId,
      value: value,
      layer: effectiveLayer(),
      profile: profile,
      macroLookup: macroLookup
    )
  }

  func handleAction(inputId: String, state: String) {
    let (profilesConfig, macroLookup) = runtime.snapshot()
    let bundleId = activeAppState.get()
    guard remapsKeys() else {
      return
    }
    let profile = resolveProfile(config: profilesConfig, bundleId: bundleId)
    dispatcher.handleAction(
      inputId: inputId,
      state: state,
      layer: effectiveLayer(),
      profile: profile,
      macroLookup: macroLookup
    )
  }

  @discardableResult
  func startWithFallback(_ start: (IOOptionBits) throws -> Void) throws -> Bool {
    do {
      try start(openOptions)
      return seizesDevice
    } catch {
      if seizesDevice && config.seizeFallback {
        try start(IOOptionBits(kIOHIDOptionsTypeNone))
        return false
      } else {
        throw error
      }
    }
  }

  func lightingDeviceKey(_ device: HIDDevice) -> String {
    let info = device.info
    let featureIds = device.reportIDs(for: .feature)
      .map(String.init)
      .joined(separator: ",")
    return "\(info.vendorId):\(info.productId):\(info.locationId):\(info.usagePage):\(info.usage):\(device.inputReportSize()):\(device.maxReportSize(for: .feature)):\(featureIds)"
  }

  func stopDeviceListeners() {
    stopLightingTimer()
    lightingChannel.replaceTransports([])
    for listener in inputListeners {
      listener.stop()
    }
    for listener in valueListeners {
      listener.stop()
    }
    inputListeners.removeAll()
    valueListeners.removeAll()
    openedLightingDeviceKeys.removeAll()
    dispatcher.stopKeyRepeat()
    previousKeys.removeAll()
    previousModifiers.removeAll()
    layerHoldTimer?.cancel()
    layerHoldTimer = nil
    layerState.resetHold()
    keymapPopupVisible = false
  }

  func applyConfiguredLighting() {
    guard config.enableLighting else {
      return
    }
    var requests: [LightingRequest] = []
    if let brightness = config.lightingBrightness {
      requests.append(
        LightingRequest(
          bytes: TartarusProLightingProtocol.brightnessReport(value: brightness),
          eventName: "brightness=\(brightness)"
        )
      )
    }

    if let staticColor = config.lightingStaticColor {
      requests.append(
        LightingRequest(
          bytes: TartarusProLightingProtocol.staticEffectReport(color: staticColor),
          eventName: "startup static=\(String(format: "%02X%02X%02X", staticColor.r, staticColor.g, staticColor.b))"
        )
      )
    }

    if let effect = config.lightingEffect {
      let payload = lightingEffectPayload(
        effect: effect,
        color1: config.lightingEffectColor1,
        color2: config.lightingEffectColor2,
        speed: config.lightingEffectSpeed.map { Int($0) }
      )
      requests.append(
        LightingRequest(
          bytes: payload.packet,
          eventName: "startup effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed)"
        )
      )
    }

    let layer = layerState.currentLayer
    requests.append(
      LightingRequest(
        bytes: TartarusProLightingProtocol.profileIndicatorReport(layer: layer),
        eventName: "layer=\(layer)"
      )
    )
    lightingChannel.sendInBackground(requests)
  }

  func attachListeners(for devices: [HIDDevice]) throws -> Int {
    let deviceByInterface = classifyInterfaces(devices: devices)
    var startedInputListenerCount = 0
    var lightingTransports: [any LightingTransport] = []
    keysSeized = seizesDevice
    wheelSeized = seizesDevice

    for interfaceIndex in usedInterfaces.sorted() where deviceByInterface[interfaceIndex] == nil {
      print("Mapping references interface \(interfaceIndex), but no matching HID interface was classified.")
    }

    for plan in planInputListeners(mapping: mapping, availableInterfaces: Set(deviceByInterface.keys)) {
      let interfaceIndex = plan.interface
      guard let device = deviceByInterface[interfaceIndex] else {
        continue
      }
      let hasAxis = plan.hasAxis
      let hasKeys = plan.hasKeys

      if hasAxis {
        let listener = HIDValueListener(device: device)
        let seized = try startWithFallback { options in
          try listener.start(handler: { event in
            let key = InputKey(
              interface: interfaceIndex,
              usagePage: event.usagePage,
              usage: event.usage,
              modifiers: []
            )

            guard let inputId = lookup[key] else {
              if config.logInputEvents, let line = unmappedValueLogLine(interface: interfaceIndex, event: event) {
                print(line)
              }
              return
            }

            let kind = mapping.inputs[inputId]?.kind ?? .axis
            let (profilesConfig, macroLookup) = runtime.snapshot()
            let bundleId = activeAppState.get()
            let profile = resolveProfile(config: profilesConfig, bundleId: bundleId)
            let layer = effectiveLayer()
            if let state = dispatcher.handleValueInput(
              inputId: inputId,
              kind: kind,
              value: event.intValue,
              layer: layer,
              profile: profile,
              macroLookup: macroLookup,
              enableOutput: enableOutput,
              scrollsNatively: !wheelSeized
            ) {
              layerState.recordInput(state: state)
              emit(InputEvent(
                inputId: inputId,
                state: state,
                value: kind == .axis ? event.intValue : nil,
                layer: layer,
                layerModifier: layerState.isHolding
              ))
            }
          }, openOptions: options)
        }
        wheelSeized = wheelSeized && seized
        valueListeners.append(listener)
        startedInputListenerCount += 1
      }

      if hasKeys {
        let listener = HIDInputListener(device: device)
        let seized = try startWithFallback { options in
          try listener.start(handler: { report in
            guard let decoded = HIDKeyboardReportDecoder.decode(report: report.bytes) else {
              return
            }

            let modifiers = Set(HIDModifierSet.toModifiers(decoded.modifiers))
            let filteredModifiers = normalizedModifiers(modifiers.filter { $0 != .leftAlt })
            let keys = decoded.keys

            if interfaceIndex == 0 {
              let previous = previousModifiers[interfaceIndex] ?? Set()
              let hasLayerNow = modifiers.contains(.leftAlt)
              let hadLayer = previous.contains(.leftAlt)

              if hasLayerNow != hadLayer {
                dispatcher.stopKeyRepeat()
              }
              if hasLayerNow && !hadLayer {
                layerState.beginHold()
                layerHoldTimer?.cancel()
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + 5.0)
                timer.setEventHandler {
                  performOnDaemonRunLoop {
                    if layerState.triggerPopup() {
                      keymapPopupVisible = true
                      keymapPopupToken += 1
                      publishStatus(lastEvent: "keymap popup")
                    }
                  }
                }
                layerHoldTimer = timer
                timer.resume()
                if config.logInputEvents {
                  print("[layer] hold start")
                }
              } else if !hasLayerNow && hadLayer {
                layerHoldTimer?.cancel()
                layerHoldTimer = nil
                let holdOutcome = layerState.endHold()
                if holdOutcome.toggled {
                  if config.logInputEvents {
                    print("[layer] switched to \(layerState.currentLayer)")
                  }
                  applyLayerLighting(layerState.currentLayer)
                  publishStatus(lastEvent: "layer switched to \(layerState.currentLayer)")
                }
                keymapPopupVisible = false
                if holdOutcome.dismissedPopup {
                  publishStatus(lastEvent: "keymap popup dismissed")
                }
                if config.logInputEvents {
                  print("[layer] hold end")
                }
              }

              previousModifiers[interfaceIndex] = modifiers
            }

            let currentSet: Set<InputKey> = Set(keys.map { key in
              InputKey(
                interface: interfaceIndex,
                usagePage: 7,
                usage: Int(key),
                modifiers: filteredModifiers
              )
            })

            let previous = previousKeys[interfaceIndex] ?? Set()
            let pressed = currentSet.subtracting(previous)
            let released = previous.subtracting(currentSet)
            previousKeys[interfaceIndex] = currentSet

            if !pressed.isEmpty {
              layerState.recordInput(state: "pressed")
            }

            for key in pressed {
              if let inputId = lookup[key] {
                let event = InputEvent(
                  inputId: inputId,
                  state: "pressed",
                  value: nil,
                  layer: effectiveLayer(),
                  layerModifier: layerState.isHolding
                )
                emit(event)
                handleAction(inputId: inputId, state: "pressed")
              } else if config.logInputEvents, key.usage != 0 {
                let reportHex = report.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                print("[unmapped] interface=\(key.interface) page=\(key.usagePage) usage=\(key.usage) report=\(reportHex)")
              }
            }

            for key in released {
              if let inputId = lookup[key] {
                let event = InputEvent(
                  inputId: inputId,
                  state: "released",
                  value: nil,
                  layer: effectiveLayer(),
                  layerModifier: layerState.isHolding
                )
                emit(event)
                handleAction(inputId: inputId, state: "released")
              }
            }
          }, openOptions: options)
        }
        keysSeized = keysSeized && seized
        let featureIds = device.reportIDs(for: .feature)
        if !featureIds.isEmpty {
          lightingTransports.append(listener)
          openedLightingDeviceKeys.insert(lightingDeviceKey(device))
        }
        inputListeners.append(listener)
        startedInputListenerCount += 1
      }
    }

    guard startedInputListenerCount > 0 else {
      return 0
    }

    if config.enableLighting && lightingTransports.isEmpty {
      for device in devices {
        let deviceKey = lightingDeviceKey(device)
        guard !openedLightingDeviceKeys.contains(deviceKey) else {
          continue
        }
        let featureIds = device.reportIDs(for: .feature)
        guard !featureIds.isEmpty else {
          continue
        }

        let listener = HIDInputListener(device: device)
        do {
          try startWithFallback { options in
            try listener.start(handler: { _ in }, openOptions: options)
          }
          lightingTransports.append(listener)
          inputListeners.append(listener)
          openedLightingDeviceKeys.insert(deviceKey)
          if config.logInputEvents {
            let info = device.info
            print("[lighting] opened dedicated listener vendor=\(info.vendorId) product=\(info.productId) location=\(info.locationId) usagePage=\(info.usagePage) usage=\(info.usage) featureIds=\(featureIds)")
          }
        } catch {
          if config.logInputEvents {
            let info = device.info
            print("[lighting] failed to open dedicated listener vendor=\(info.vendorId) product=\(info.productId) location=\(info.locationId) usagePage=\(info.usagePage) usage=\(info.usage): \(error.localizedDescription)")
          }
        }
      }
    }

    lightingChannel.replaceTransports(lightingTransports)
    return startedInputListenerCount
  }

  let initialDevices = try deviceMonitor.start(
    onMatched: { device in
      guard let event = connectionTracker.deviceMatched(device.runtimeIdentifier) else {
        return
      }
      activeDevices.append(device)
      stopDeviceListeners()
      var startedListeners = 0
      do {
        startedListeners = try attachListeners(for: activeDevices)
      } catch {
        print("[hid] failed to reopen listeners on device connect: \(error.localizedDescription)")
      }
      startNativeKeyBlock()
      if startedListeners > 0 {
        scheduleConfiguredLighting()
      }
      if event.becameConnected {
        print("[hid] device connected")
      }
      publishStatus(lastEvent: event.becameConnected ? "device connected" : "interface connected")
    },
    onRemoved: { device in
      guard let event = connectionTracker.deviceRemoved(device.runtimeIdentifier) else {
        return
      }
      activeDevices.removeAll { $0.isSameDevice(as: device) }
      if event.shouldReleaseHeldKeys {
        dispatcher.releaseAll()
      }
      stopDeviceListeners()
      if event.shouldReopenListeners {
        do {
          if try attachListeners(for: activeDevices) > 0 {
            scheduleConfiguredLighting()
          }
        } catch {
          print("[hid] failed to reopen remaining listeners after disconnect: \(error.localizedDescription)")
        }
      }
      if event.becameDisconnected {
        stopKeyBlockTimers()
        nativeKeysBlocked = false
        print("[hid] device disconnected")
      }
      publishStatus(lastEvent: event.becameDisconnected ? "device disconnected" : "interface disconnected")
    }
  )

  if initialDevices.isEmpty {
    deviceMonitor.stop()
    print("No HID devices found for vendorId=\(mapping.device.vendorId) productId=\(mapping.device.productId)")
    publishStatus(lastEvent: "no devices found")
    return
  }

  for device in initialDevices {
    _ = connectionTracker.deviceMatched(device.runtimeIdentifier)
    activeDevices.append(device)
  }

  let startedDeviceListeners = try attachListeners(for: activeDevices)

  if startedDeviceListeners == 0 {
    stopDeviceListeners()
    deviceMonitor.stop()
    print("No listeners started. Check mapping inputs.")
    publishStatus(lastEvent: "no listeners started")
    return
  }

  let stopDaemon: () -> Void = {
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
      keyBlocker.stop()
      exit(0)
    }
    performOnDaemonRunLoop {
      stopKeyBlockTimers()
      dispatcher.releaseAll()
      stopDeviceListeners()
      deviceMonitor.stop()
      CFRunLoopStop(daemonRunLoop)
    }
  }

  let signalSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
  signal(SIGINT, SIG_IGN)
  signalSource.setEventHandler(handler: stopDaemon)
  signalSource.resume()

  let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
  signal(SIGTERM, SIG_IGN)
  termSource.setEventHandler(handler: stopDaemon)
  termSource.resume()

  let reloadSource = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
  signal(SIGUSR1, SIG_IGN)
  reloadSource.setEventHandler {
    let result = runtime.reload(
      loadProfiles: { try loadProfiles(config: config) },
      loadMacros: { try loadMacros(config: config) }
    )
    if let profilesError = result.profilesError {
      print("[reload] failed to load profiles (keeping previous): \(profilesError)")
    }
    if let macrosError = result.macrosError {
      print("[reload] failed to load macros (keeping previous): \(macrosError)")
    }
    if result.succeeded {
      print("[reload] profiles and macros reloaded")
      performOnDaemonRunLoop {
        dispatcher.stopKeyRepeat()
        publishStatus(lastEvent: "reloaded profiles/macros")
      }
    } else {
      performOnDaemonRunLoop {
        publishStatus(lastEvent: "reload failed")
      }
    }
  }
  reloadSource.resume()

  if seizesDevice && !keysSeized {
    print("The keys could not be seized, which macOS allows only as root; continuing without seizing them.")
  }
  if enableOutput {
    print(wheelSeized
      ? "The wheel is seized, so it does only what its bindings say."
      : "The wheel is not seized, so it keeps its own scrolling and click besides any other binding.")
  }
  print("GehennaDaemon running. Ctrl+C to stop.")
  publishStatus(lastEvent: config.enableOutput && !canPostEvents ? "Accessibility permission missing" : "daemon started")
  startNativeKeyBlock()
  scheduleConfiguredLighting()
  CFRunLoopRun()
}

func classifyInterfaces(devices: [HIDDevice]) -> [Int: HIDDevice] {
  var result: [Int: HIDDevice] = [:]

  for device in devices {
    let elements = device.elements()
    let hasWheel = elements.contains { element in
      element.usagePage == 0x01 && element.usage == 0x38
    }
    let reportSize = device.inputReportSize()

    if hasWheel, result[1] == nil {
      result[1] = device
      continue
    }

    if reportSize <= 8, result[0] == nil {
      result[0] = device
      continue
    }

    if result[2] == nil {
      result[2] = device
    }
  }

  return result
}

public func runGehennaDaemon(arguments: [String] = CommandLine.arguments) -> Int32 {
  _ = signal(SIGPIPE, SIG_IGN)
  setbuf(stdout, nil)
  setbuf(stderr, nil)
  let execPath = arguments.first ?? "(unknown)"
  let argList = arguments.dropFirst().joined(separator: " ")
  print("[startup] exec=\(execPath) pid=\(getpid()) ppid=\(getppid()) uid=\(getuid()) euid=\(geteuid()) args=\(argList)")
  let config = parseArgs(arguments: arguments)
  do {
    let mapping = try loadMapping(config: config)
    print("Loaded mapping: \(mapping.layout.name) for \(mapping.device.name)")
    let profiles = try? loadProfiles(config: config)
    let macros = (try? loadMacros(config: config)) ?? MacroLibrary(macros: [])
    if profiles != nil {
      print("Loaded profiles.")
    } else {
      print("No profiles loaded (output disabled).")
    }
    if config.enableOutput {
      print("Output injection enabled.")
    } else {
      print("Output injection disabled.")
    }
    if config.enableLighting {
      var components: [String] = []
      if let brightness = config.lightingBrightness {
        components.append("brightness=\(brightness)")
      }
      if let staticColor = config.lightingStaticColor {
        components.append("static=\(String(format: "%02X%02X%02X", staticColor.r, staticColor.g, staticColor.b))")
      }
      if let effect = config.lightingEffect {
        components.append("effect=\(effect.rawValue)")
      }
      if let color1 = config.lightingEffectColor1 {
        components.append("effectColor1=\(String(format: "%02X%02X%02X", color1.r, color1.g, color1.b))")
      }
      if let color2 = config.lightingEffectColor2 {
        components.append("effectColor2=\(String(format: "%02X%02X%02X", color2.r, color2.g, color2.b))")
      }
      if let speed = config.lightingEffectSpeed {
        components.append("effectSpeed=\(speed)")
      }
      if components.isEmpty {
        print("Lighting enabled.")
      } else {
        print("Lighting enabled (\(components.joined(separator: ", "))).")
      }
    } else {
      print("Lighting disabled.")
    }
    if config.seize {
      if config.seizeFallback {
        print("Seize mode enabled (fallback allowed).")
      } else {
        print("Seize mode enabled (strict).")
      }
    }
    try startDaemon(mapping: mapping, profiles: profiles, macros: macros, config: config)
    return 0
  } catch {
    print("Error: \(error.localizedDescription)")
    return 2
  }
}
