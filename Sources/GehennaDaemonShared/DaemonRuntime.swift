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
  let suppressMapped: Bool
  let injectOnRelease: Bool
  let logKeyboardType: Bool
  let suppressKeyboardType: Int?
  let logTapAll: Bool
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
  var suppressMapped = false
  var injectOnRelease = true
  var logKeyboardType = false
  var suppressKeyboardType: Int?
  var logTapAll = false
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
      suppressMapped = true
    case "--seize":
      seize = true
    case "--seize-fallback":
      seizeFallback = true
    case "--allow-native":
      suppressMapped = false
    case "--inject-release":
      injectOnRelease = true
    case "--log-keyboard-type":
      logKeyboardType = true
    case "--suppress-keyboard-type":
      index += 1
      if index < args.count {
        suppressKeyboardType = Int(args[index])
      }
    case "--log-tap":
      logTapAll = true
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
    suppressMapped: suppressMapped,
    injectOnRelease: injectOnRelease,
    logKeyboardType: logKeyboardType,
    suppressKeyboardType: suppressKeyboardType,
    logTapAll: logTapAll,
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

  public init() {}

  public mutating func setMessage(_ message: String, forRunningState runningState: Bool? = nil) {
    status = message
    stickyForRunningState = runningState ?? isRunning
  }

  public mutating func refresh(isRunning running: Bool, pid: pid_t, force: Bool = false) -> String {
    isRunning = running
    if force || stickyForRunningState == nil || stickyForRunningState != running {
      stickyForRunningState = nil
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
  let loader = MappingLoader()
  if let mappingPath = config.mappingPath {
    return try loader.load(from: URL(fileURLWithPath: mappingPath))
  }
  if let url = defaultMappingURL() {
    return try loader.load(from: url)
  }

  throw MappingError.fileNotFound
}

func loadProfiles(config: DaemonConfig) throws -> ProfilesConfig {
  let loader = ProfilesLoader()
  if let profilesPath = config.profilesPath {
    return try loader.load(from: URL(fileURLWithPath: profilesPath))
  }
  if let url = defaultProfilesURL() {
    return try loader.load(from: url)
  }

  throw ProfilesError.fileNotFound
}

func loadMacros(config: DaemonConfig) throws -> MacroLibrary {
  let loader = MacroLibraryLoader()
  if let macrosPath = config.macrosPath {
    return try loader.load(from: URL(fileURLWithPath: macrosPath))
  }
  if let url = defaultMacrosURL() {
    return try loader.load(from: url)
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

  mutating func removeAction(for inputId: String) -> Action? {
    actions.removeValue(forKey: inputId)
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

  func allInputIds() -> [String] {
    queue.sync {
      Array(entries.keys)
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
    guard let keyCode = HIDKeyMap.keyCode(forUsage: usage) else {
      print("[inject] Unknown HID usage \(usage)")
      return
    }

    guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: isDown) else {
      return
    }

    event.flags = cgFlags(forUsage: usage, modifiers: modifiers, isDown: isDown)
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
    guard let event = CGEvent(
      scrollWheelEvent2Source: source,
      units: .line,
      wheelCount: 1,
      wheel1: Int32(delta),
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

final class EventSuppressor {
  private let window: TimeInterval
  private var recent: [InputKey: CFAbsoluteTime] = [:]
  private var recentKeyCodes: [CGKeyCode: CFAbsoluteTime] = [:]
  private let queue = DispatchQueue(label: "gehenna.suppressor")

  init(window: TimeInterval) {
    self.window = window
  }

  func record(_ key: InputKey) {
    let now = CFAbsoluteTimeGetCurrent()
    queue.sync {
      recent[key] = now
    }
  }

  func recordKeyCode(_ keyCode: CGKeyCode) {
    let now = CFAbsoluteTimeGetCurrent()
    queue.sync {
      recentKeyCodes[keyCode] = now
    }
  }

  func shouldSuppress(_ key: InputKey) -> Bool {
    let now = CFAbsoluteTimeGetCurrent()
    return queue.sync {
      guard let last = recent[key] else {
        return false
      }
      return (now - last) <= window
    }
  }

  func shouldSuppressKeyCode(_ keyCode: CGKeyCode) -> Bool {
    let now = CFAbsoluteTimeGetCurrent()
    return queue.sync {
      guard let last = recentKeyCodes[keyCode] else {
        return false
      }
      return (now - last) <= window
    }
  }
}

final class SuppressedKeySet {
  private var active: Set<CGKeyCode> = []
  private let queue = DispatchQueue(label: "gehenna.suppressset")

  func add(_ keyCode: CGKeyCode) {
    _ = queue.sync {
      active.insert(keyCode)
    }
  }

  func remove(_ keyCode: CGKeyCode) {
    _ = queue.sync {
      active.remove(keyCode)
    }
  }

  func contains(_ keyCode: CGKeyCode) -> Bool {
    queue.sync {
      active.contains(keyCode)
    }
  }

  func clear() {
    queue.sync {
      active.removeAll()
    }
  }
}

final class KeyEventTap {
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var runLoop: CFRunLoop?
  private let handler: (CGEventType, CGEvent) -> Unmanaged<CGEvent>?

  init(handler: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?) {
    self.handler = handler
  }

  func start() {
    let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap,
      place: .headInsertEventTap,
      options: .defaultTap,
      eventsOfInterest: CGEventMask(mask),
      callback: { proxy, type, event, userInfo in
        guard let userInfo else {
          return Unmanaged.passUnretained(event)
        }
        let tap = Unmanaged<KeyEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return tap.handler(type, event) ?? Unmanaged.passUnretained(event)
      },
      userInfo: Unmanaged.passUnretained(self).toOpaque()
    ) else {
      print("Failed to create key event tap. Ensure Accessibility permission is granted.")
      return
    }

    self.tap = tap
    self.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    if let source {
      let currentRunLoop: CFRunLoop = CFRunLoopGetCurrent()
      self.runLoop = currentRunLoop
      CFRunLoopAddSource(currentRunLoop, source, .commonModes)
    }
    CGEvent.tapEnable(tap: tap, enable: true)
  }

  func stop() {
    if let source {
      let targetRunLoop: CFRunLoop = runLoop ?? CFRunLoopGetCurrent()
      CFRunLoopRemoveSource(targetRunLoop, source, .commonModes)
    }
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
    }
    source = nil
    tap = nil
    runLoop = nil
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
  private let injector: EventInjecting
  private let macroRunner: MacroRunner
  private let injectOnRelease: Bool
  private let heldModifiers: HeldModifiersTracker
  private var heldInputs = HeldInputs()
  private var lastDpadEffective: String?
  private var pressedValueButtons: Set<String> = []
  private var activeProfileId: UUID?
  private var activeLayer: Int?

  init(
    injector: EventInjecting,
    macroRunner: MacroRunner,
    injectOnRelease: Bool = true
  ) {
    self.injector = injector
    self.macroRunner = macroRunner
    self.injectOnRelease = injectOnRelease
    self.heldModifiers = macroRunner.heldModifiers
  }

  private func syncContext(profile: LayeredProfile?, layer: Int) {
    let nextProfileId = profile?.id
    if let activeProfileId, activeProfileId != nextProfileId {
      releaseHeldModifiers()
    } else if let activeLayer, activeLayer != layer {
      releaseHeldModifiers()
    }
    activeProfileId = nextProfileId
    activeLayer = layer
  }

  func handleContextChange(profileId: UUID?, layer: Int) {
    let changed = (activeProfileId != nil && activeProfileId != profileId)
      || (activeLayer != nil && activeLayer != layer)
    activeProfileId = profileId
    activeLayer = layer
    if changed {
      releaseHeldModifiers()
    }
  }

  func releaseHeldModifiers() {
    let modifierInputIds = heldModifiers.allInputIds().sorted()
    guard !modifierInputIds.isEmpty else {
      return
    }
    for inputId in modifierInputIds {
      heldModifiers.remove(inputId: inputId)
      guard let action = heldInputs.removeAction(for: inputId),
            action.type == .key,
            injectOnRelease,
            let keyCode = action.keyCode else {
        continue
      }
      let remaining = heldModifiers.activeModifiers()
      injector.sendKey(
        usage: keyCode,
        modifiers: mergedModifiers(action.modifiers, with: remaining),
        isDown: false
      )
    }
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
      }
    case .macro:
      guard state == "pressed" else {
        return
      }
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
    syncContext(profile: profile, layer: layer)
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
    macroLookup: [UUID: Macro]
  ) {
    syncContext(profile: profile, layer: layer)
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
    enableOutput: Bool = true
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
          macroLookup: macroLookup
        )
      }
      return "axis"
    }
  }

  func releaseAll() {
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

func startDaemon(mapping: DeviceMapping, profiles: ProfilesConfig?, macros: MacroLibrary, config: DaemonConfig) throws {
  guard let instanceLock = SingleInstanceLock.acquire(waitingUpTo: 2) else {
    throw DaemonError.alreadyRunning
  }
  defer {
    instanceLock.release()
  }

  let lookup = buildLookup(mapping: mapping)
  let mappedUsages: Set<Int> = Set(
    mapping.inputs.values.compactMap { input in
      if input.kind == .button, input.hid.usagePage == 7, input.hid.interface != 1 {
        return input.hid.usage
      }
      return nil
    }
  )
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
  let enableOutput = config.enableOutput && profiles != nil
  let suppressor = EventSuppressor(window: 0.15)
  let suppressedKeys = SuppressedKeySet()
  var eventTap: KeyEventTap?
  let daemonRunLoop = CFRunLoopGetCurrent()
  var tartarusKeyboardType: Int? = config.suppressKeyboardType
  let openOptions = config.seize
    ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
    : IOOptionBits(kIOHIDOptionsTypeNone)
  var seizeFallbackInterfaceCount = 0
  var lastBundleId: String? = nil
  let activeAppState = ActiveAppState()
  let statusPublisher = StatusPublisher()
  var keymapPopupToken = 0
  var layerHoldTimer: DispatchSourceTimer?
  var keymapPopupVisible = false
  var lightingListeners: [HIDInputListener] = []
  var activeLightingListenerIndex = 0

  if config.enableOutput && profiles == nil {
    print("Output enabled but no profiles loaded. Output will remain disabled.")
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
        let (profilesConfig, _) = runtime.snapshot()
        let profile = resolveProfile(config: profilesConfig, bundleId: newBundleId)
        dispatcher.handleContextChange(profileId: profile?.id, layer: effectiveLayer())
        publishStatus(lastEvent: "app switched")
      }
    }
  }) {
    listeners.append(server)
  }
  if let statusServer = startStatusServer(publisher: statusPublisher) {
    listeners.append(statusServer)
  }

  func emit(_ event: InputEvent) {
    if config.logInputEvents {
      if let value = event.value {
        print("[\(event.state)] \(event.inputId) value=\(value) layer=\(event.layer) mod=\(event.layerModifier)")
      } else {
        print("[\(event.state)] \(event.inputId) layer=\(event.layer) mod=\(event.layerModifier)")
      }
    }
    let suffix = event.value != nil ? " value=\(event.value ?? 0)" : ""
    publishStatus(lastEvent: "\(event.inputId) \(event.state)\(suffix)")
  }

  @discardableResult
  func writeLightingReport(_ request: [UInt8], eventName: String) -> [UInt8]? {
    guard config.enableLighting else {
      return nil
    }
    guard !lightingListeners.isEmpty else {
      return nil
    }

    var lastError: Error?
    for offset in 0..<lightingListeners.count {
      let index = (activeLightingListenerIndex + offset) % lightingListeners.count
      let listener = lightingListeners[index]
      do {
        try listener.setReport(type: .feature, reportId: 0, bytes: request)
        let response = try listener.getReport(
          type: .feature,
          reportId: 0,
          length: TartarusProLightingProtocol.reportLength
        )
        activeLightingListenerIndex = index
        if !TartarusProLightingProtocol.isSuccessfulResponse(response), config.logInputEvents {
          print("[lighting] \(eventName) non-success status=\(response.first ?? 0)")
        }
        return response
      } catch {
        lastError = error
      }
    }

    if let lastError {
      print("Lighting transport error: \(lastError.localizedDescription)")
    }
    return nil
  }

  func applyLayerLighting(_ layer: Int) {
    let request = TartarusProLightingProtocol.profileIndicatorReport(layer: layer)
    writeLightingReport(request, eventName: "layer=\(layer)")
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
    guard !lightingListeners.isEmpty else {
      return DaemonControlResponse(ok: false, message: "No lighting interface is open.", readbackHex: nil)
    }

    var summary: [String] = []
    var readbackHex: String?

    if let brightness = request.brightness {
      guard (0...255).contains(brightness) else {
        return DaemonControlResponse(ok: false, message: "Invalid brightness \(brightness).", readbackHex: nil)
      }
      let packet = TartarusProLightingProtocol.brightnessReport(value: UInt8(brightness))
      guard let response = writeLightingReport(packet, eventName: "control brightness=\(brightness)") else {
        return DaemonControlResponse(ok: false, message: "Failed to write brightness packet.", readbackHex: nil)
      }
      summary.append("brightness=\(brightness) status=\(response.first ?? 0)")
    }

    if let staticColorHex = request.staticColorHex {
      guard let color = TartarusProLightingColor.fromHexString(staticColorHex) else {
        return DaemonControlResponse(ok: false, message: "Invalid static color '\(staticColorHex)'.", readbackHex: nil)
      }
      let packet = TartarusProLightingProtocol.staticEffectReport(color: color)
      guard let response = writeLightingReport(packet, eventName: "control static=\(staticColorHex)") else {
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
      guard let response = writeLightingReport(packet, eventName: "control layer=\(layer)") else {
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
      guard let response = writeLightingReport(
        payload.packet,
        eventName: "control effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed)"
      ) else {
        return DaemonControlResponse(ok: false, message: "Failed to write effect packet.", readbackHex: nil)
      }
      summary.append(
        "effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed) status=\(response.first ?? 0)"
      )
    }

    if request.readback == true {
      let packet = TartarusProLightingProtocol.getStaticEffectReport()
      guard let response = writeLightingReport(packet, eventName: "control readback") else {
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
    guard enableOutput else {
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

  func modifiersFromFlags(_ flags: CGEventFlags) -> [HIDModifier] {
    var modifiers: [HIDModifier] = []
    if flags.contains(.maskControl) { modifiers.append(.leftControl) }
    if flags.contains(.maskShift) { modifiers.append(.leftShift) }
    if flags.contains(.maskAlternate) { modifiers.append(.leftAlt) }
    if flags.contains(.maskCommand) { modifiers.append(.leftGUI) }
    return normalizedModifiers(modifiers)
  }

  func keyCodeToUsage(_ keyCode: CGKeyCode) -> Int? {
    HIDKeyMap.usage(forKeyCode: Int(keyCode))
  }

  if enableOutput {
    eventTap = KeyEventTap { type, event in
      guard type == .keyDown || type == .keyUp else {
        return Unmanaged.passUnretained(event)
      }

      let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
      let keyboardType = Int(event.getIntegerValueField(.keyboardEventKeyboardType))
      if config.logTapAll {
        let flags = event.flags
        let kind = type == .keyDown ? "down" : "up"
        let sourceTag = event.getIntegerValueField(.eventSourceUserData)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat)
        print("[tap] \(kind) keyCode=\(keyCode) keyboardType=\(keyboardType) flags=\(flags.rawValue) source=\(sourceTag) repeat=\(isRepeat)")
      }

      if event.getIntegerValueField(.eventSourceUserData) == EventInjector.sourceTag {
        return Unmanaged.passUnretained(event)
      }

      guard let usage = keyCodeToUsage(keyCode) else {
        return Unmanaged.passUnretained(event)
      }

      if config.logKeyboardType {
        let flags = event.flags
        let kind = type == .keyDown ? "down" : "up"
        print("[tap] \(kind) keyCode=\(keyCode) keyboardType=\(keyboardType) flags=\(flags.rawValue)")
      }

      if let suppressType = tartarusKeyboardType, keyboardType == suppressType {
        return nil
      }

      if tartarusKeyboardType == nil, mappedUsages.contains(usage) {
        tartarusKeyboardType = keyboardType
        if config.logKeyboardType || config.logTapAll {
          print("[tap] learned keyboardType=\(keyboardType) for mapped usage \(usage)")
        }
        return nil
      }

      if config.suppressMapped, suppressedKeys.contains(keyCode) {
        return nil
      }

      if config.suppressMapped, suppressor.shouldSuppressKeyCode(keyCode) {
        return nil
      }

      let flags = event.flags
      let modifiers = modifiersFromFlags(flags)
      let candidates = [
        InputKey(interface: 2, usagePage: 7, usage: usage, modifiers: modifiers),
        InputKey(interface: 0, usagePage: 7, usage: usage, modifiers: modifiers)
      ]

      if config.suppressMapped {
        for key in candidates {
          if lookup[key] != nil {
            return nil
          }
          if suppressor.shouldSuppress(key) {
            return nil
          }
          let unmodified = InputKey(
            interface: key.interface,
            usagePage: key.usagePage,
            usage: key.usage,
            modifiers: []
          )
          if suppressor.shouldSuppress(unmodified) {
            return nil
          }
        }
      }

      return Unmanaged.passUnretained(event)
    }
    eventTap?.start()
  }

  func startWithFallback(_ start: (IOOptionBits) throws -> Void) throws {
    do {
      try start(openOptions)
    } catch {
      if config.seize && config.seizeFallback {
        seizeFallbackInterfaceCount += 1
        try start(IOOptionBits(kIOHIDOptionsTypeNone))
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
    for listener in inputListeners {
      listener.stop()
    }
    for listener in valueListeners {
      listener.stop()
    }
    inputListeners.removeAll()
    valueListeners.removeAll()
    lightingListeners.removeAll()
    openedLightingDeviceKeys.removeAll()
    activeLightingListenerIndex = 0
    previousKeys.removeAll()
    previousModifiers.removeAll()
    suppressedKeys.clear()
    layerHoldTimer?.cancel()
    layerHoldTimer = nil
    layerState.resetHold()
    keymapPopupVisible = false
  }

  func applyConfiguredLighting() {
    if config.enableLighting, let brightness = config.lightingBrightness {
      let request = TartarusProLightingProtocol.brightnessReport(value: brightness)
      writeLightingReport(request, eventName: "brightness=\(brightness)")
    }

    if config.enableLighting, let staticColor = config.lightingStaticColor {
      let request = TartarusProLightingProtocol.staticEffectReport(color: staticColor)
      writeLightingReport(
        request,
        eventName: "startup static=\(String(format: "%02X%02X%02X", staticColor.r, staticColor.g, staticColor.b))"
      )
    }

    if config.enableLighting, let effect = config.lightingEffect {
      let payload = lightingEffectPayload(
        effect: effect,
        color1: config.lightingEffectColor1,
        color2: config.lightingEffectColor2,
        speed: config.lightingEffectSpeed.map { Int($0) }
      )
      writeLightingReport(
        payload.packet,
        eventName: "startup effect=\(effect.rawValue) color1=\(payload.color1Hex) color2=\(payload.color2Hex) speed=\(payload.speed)"
      )
    }

    if config.enableLighting {
      applyLayerLighting(layerState.currentLayer)
    }
  }

  func attachListeners(for devices: [HIDDevice]) throws -> Int {
    let deviceByInterface = classifyInterfaces(devices: devices)
    var startedInputListenerCount = 0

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
        try startWithFallback { options in
          try listener.start(handler: { event in
            let key = InputKey(
              interface: interfaceIndex,
              usagePage: event.usagePage,
              usage: event.usage,
              modifiers: []
            )

            guard let inputId = lookup[key] else {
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
              enableOutput: enableOutput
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
        valueListeners.append(listener)
        startedInputListenerCount += 1
      }

      if hasKeys {
        let listener = HIDInputListener(device: device)
        try startWithFallback { options in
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

              if hasLayerNow && !hadLayer {
                layerState.beginHold()
                let (profilesConfig, _) = runtime.snapshot()
                let profile = resolveProfile(config: profilesConfig, bundleId: activeAppState.get())
                dispatcher.handleContextChange(profileId: profile?.id, layer: effectiveLayer())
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
                let (profilesConfig, _) = runtime.snapshot()
                let profile = resolveProfile(config: profilesConfig, bundleId: activeAppState.get())
                dispatcher.handleContextChange(profileId: profile?.id, layer: effectiveLayer())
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

            func recordSuppression(_ key: InputKey) {
              suppressor.record(key)
              if !key.modifiers.isEmpty {
                let unmodified = InputKey(
                  interface: key.interface,
                  usagePage: key.usagePage,
                  usage: key.usage,
                  modifiers: []
                )
                suppressor.record(unmodified)
              }
              if let keyCode = HIDKeyMap.keyCode(forUsage: key.usage) {
                suppressor.recordKeyCode(CGKeyCode(keyCode))
              }
            }

            for key in pressed {
              if let inputId = lookup[key] {
                if let keyCode = HIDKeyMap.keyCode(forUsage: key.usage), config.suppressMapped {
                  suppressedKeys.add(CGKeyCode(keyCode))
                }
                let event = InputEvent(
                  inputId: inputId,
                  state: "pressed",
                  value: nil,
                  layer: effectiveLayer(),
                  layerModifier: layerState.isHolding
                )
                emit(event)
                if enableOutput {
                  recordSuppression(key)
                }
                handleAction(inputId: inputId, state: "pressed")
              }
            }

            for key in released {
              if let inputId = lookup[key] {
                if let keyCode = HIDKeyMap.keyCode(forUsage: key.usage), config.suppressMapped {
                  suppressedKeys.remove(CGKeyCode(keyCode))
                }
                let event = InputEvent(
                  inputId: inputId,
                  state: "released",
                  value: nil,
                  layer: effectiveLayer(),
                  layerModifier: layerState.isHolding
                )
                emit(event)
                if enableOutput {
                  recordSuppression(key)
                }
                handleAction(inputId: inputId, state: "released")
              }
            }
          }, openOptions: options)
        }
        let featureIds = device.reportIDs(for: .feature)
        if !featureIds.isEmpty {
          lightingListeners.append(listener)
          openedLightingDeviceKeys.insert(lightingDeviceKey(device))
        }
        inputListeners.append(listener)
        startedInputListenerCount += 1
      }
    }

    guard startedInputListenerCount > 0 else {
      return 0
    }

    if config.enableLighting && lightingListeners.isEmpty {
      for device in devices {
        let deviceKey = lightingDeviceKey(device)
        guard !openedLightingDeviceKeys.contains(deviceKey) else {
          continue
        }
        let featureIds = device.reportIDs(for: .feature)
        let maxFeatureSize = device.maxReportSize(for: .feature)
        guard !featureIds.isEmpty || maxFeatureSize > 0 else {
          continue
        }

        let listener = HIDInputListener(device: device)
        do {
          try startWithFallback { options in
            try listener.start(handler: { _ in }, openOptions: options)
          }
          lightingListeners.append(listener)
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

    applyConfiguredLighting()
    return startedInputListenerCount
  }

  let initialDevices = try deviceMonitor.start(
    onMatched: { device in
      guard let event = connectionTracker.deviceMatched(device.runtimeIdentifier) else {
        return
      }
      activeDevices.append(device)
      stopDeviceListeners()
      do {
        _ = try attachListeners(for: activeDevices)
      } catch {
        print("[hid] failed to reopen listeners on device connect: \(error.localizedDescription)")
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
          _ = try attachListeners(for: activeDevices)
        } catch {
          print("[hid] failed to reopen remaining listeners after disconnect: \(error.localizedDescription)")
        }
      }
      if event.becameDisconnected {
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
      exit(0)
    }
    performOnDaemonRunLoop {
      dispatcher.releaseAll()
      stopDeviceListeners()
      deviceMonitor.stop()
      eventTap?.stop()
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
        dispatcher.releaseHeldModifiers()
        publishStatus(lastEvent: "reloaded profiles/macros")
      }
    } else {
      performOnDaemonRunLoop {
        publishStatus(lastEvent: "reload failed")
      }
    }
  }
  reloadSource.resume()

  if seizeFallbackInterfaceCount > 0 {
    print("Seize failed for \(seizeFallbackInterfaceCount) interface(s); continuing without seize.")
  }
  print("GehennaDaemon running. Ctrl+C to stop.")
  publishStatus(lastEvent: "daemon started")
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
