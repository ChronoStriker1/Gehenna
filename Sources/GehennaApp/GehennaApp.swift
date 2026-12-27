import AppKit
import GehennaCore
import GehennaDaemonShared
import SwiftUI
import Darwin
import ApplicationServices
import ServiceManagement

enum AppSettingKey {
  static let startMinimized = "gehenna.startMinimized"
  static let autoStartDaemon = "gehenna.autoStartDaemon"
  static let closeToTray = "gehenna.closeToTray"
  static let runAtLogin = "gehenna.runAtLogin"
  static let hideDockIcon = "gehenna.hideDockIcon"
  static let logInputEvents = "gehenna.logInputEvents"
  static let startupLightingBrightness = "gehenna.startupLightingBrightness"
  static let startupLightingEffect = "gehenna.startupLightingEffect"
  static let startupLightingEffectColor1 = "gehenna.startupLightingEffectColor1"
  static let startupLightingEffectColor2 = "gehenna.startupLightingEffectColor2"
  static let startupLightingEffectSpeed = "gehenna.startupLightingEffectSpeed"
}

enum AppInfo {
  static let version = "0.7.7"
}

private let gehennaDaemonModeFlag = DaemonProcessMatcher.daemonModeFlag

private func daemonModeArgumentsFromCommandLine(_ commandLine: [String] = CommandLine.arguments) -> [String]? {
  guard commandLine.contains(gehennaDaemonModeFlag) else {
    return nil
  }
  var daemonArgs: [String] = [commandLine.first ?? "GehennaApp"]
  daemonArgs.append(contentsOf: commandLine.dropFirst().filter { $0 != gehennaDaemonModeFlag })
  return daemonArgs
}

@MainActor
final class DaemonController: ObservableObject {
  static let shared = DaemonController()

  @Published var status = "Idle"
  @Published var isRunning = false
  @Published var logText = "Log output will appear here."
  @Published var currentLayer = 1
  @Published var deviceConnected = false
  @Published var lastEvent: String? = nil
  @Published var profileName: String? = nil
  @Published var activeBundleId: String? = nil
  @Published var activeAppStatus: String? = nil
  @Published var showKeymapPopup = false

  private var statusPresenter = DaemonStatusPresenter()
  private var liveState = DaemonLiveState()
  private var lastExternalBundleId: String? = nil
  private var workspaceObserver: NSObjectProtocol? = nil
  private var statusReader: DispatchSourceRead? = nil
  private var daemonPID: pid_t = 0

  @Published var startMinimized: Bool {
    didSet { UserDefaults.standard.set(startMinimized, forKey: AppSettingKey.startMinimized) }
  }
  @Published var autoStartDaemon: Bool {
    didSet { UserDefaults.standard.set(autoStartDaemon, forKey: AppSettingKey.autoStartDaemon) }
  }
  @Published var closeToTray: Bool {
    didSet { UserDefaults.standard.set(closeToTray, forKey: AppSettingKey.closeToTray) }
  }
  @Published var runAtLogin: Bool {
    didSet {
      UserDefaults.standard.set(runAtLogin, forKey: AppSettingKey.runAtLogin)
      guard oldValue != runAtLogin, !syncingRunAtLogin else { return }
      applyRunAtLoginPreference(runAtLogin)
    }
  }
  @Published var hideDockIcon: Bool {
    didSet {
      UserDefaults.standard.set(hideDockIcon, forKey: AppSettingKey.hideDockIcon)
      applyDockIconVisibility()
    }
  }
  @Published var logInputEvents: Bool {
    didSet { UserDefaults.standard.set(logInputEvents, forKey: AppSettingKey.logInputEvents) }
  }
  @Published var startupLightingBrightness: Int {
    didSet { UserDefaults.standard.set(startupLightingBrightness, forKey: AppSettingKey.startupLightingBrightness) }
  }
  @Published var startupLightingEffect: String {
    didSet { UserDefaults.standard.set(startupLightingEffect, forKey: AppSettingKey.startupLightingEffect) }
  }
  @Published var startupLightingEffectColor1: String {
    didSet { UserDefaults.standard.set(startupLightingEffectColor1, forKey: AppSettingKey.startupLightingEffectColor1) }
  }
  @Published var startupLightingEffectColor2: String {
    didSet { UserDefaults.standard.set(startupLightingEffectColor2, forKey: AppSettingKey.startupLightingEffectColor2) }
  }
  @Published var startupLightingEffectSpeed: Int {
    didSet { UserDefaults.standard.set(startupLightingEffectSpeed, forKey: AppSettingKey.startupLightingEffectSpeed) }
  }
  @Published var lightingDiagnostics = ""
  @Published var lightingReadbackHex: String? = nil

  private var timer: Timer?
  private var daemonLaunchTask: Process?
  private var daemonLogHandle: FileHandle?
  private var isStoppingDaemon = false
  private var syncingRunAtLogin = false

  private func appLogURL() -> URL? {
    let fm = FileManager.default
    guard let logsDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Gehenna", isDirectory: true)
    else {
      return nil
    }
    try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
    return logsDir.appendingPathComponent("app.log")
  }

  private func logApp(_ message: String) {
    guard let url = appLogURL() else { return }
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if FileManager.default.fileExists(atPath: url.path),
       let handle = try? FileHandle(forWritingTo: url) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? data.write(to: url, options: .atomic)
    }
  }

  private func daemonLogURL() -> URL? {
    let fm = FileManager.default
    let logsDir = fm.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/Gehenna", isDirectory: true)
    try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
    return logsDir.appendingPathComponent("daemon.log")
  }

  private func configureDaemonLogging(for process: Process) {
    releaseDaemonLoggingHandle()
    guard let logURL = daemonLogURL() else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: logURL.path) {
      fm.createFile(atPath: logURL.path, contents: nil)
    }
    guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
    _ = try? handle.seekToEnd()
    process.standardOutput = handle
    process.standardError = handle
    daemonLogHandle = handle
  }

  private func releaseDaemonLoggingHandle() {
    try? daemonLogHandle?.close()
    daemonLogHandle = nil
  }

  private func pgrepExactPIDs(named processName: String) -> [pid_t] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-x", processName]
    let output = Pipe()
    process.standardOutput = output
    do {
      try process.run()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let text = String(data: data, encoding: .utf8) ?? ""
      let selfPID = getpid()
      return text
        .split(whereSeparator: \.isNewline)
        .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .filter { $0 != selfPID }
    } catch {
      return []
    }
  }

  private func runningDaemonPIDs() -> [pid_t] {
    var matched = pgrepExactPIDs(named: "GehennaDaemon")
    let appPIDs = pgrepExactPIDs(named: "GehennaApp")
    if !appPIDs.isEmpty {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/ps")
      process.arguments = ["-ww", "-p", appPIDs.map(String.init).joined(separator: ","), "-o", "pid=,args="]
      let output = Pipe()
      process.standardOutput = output
      if (try? process.run()) != nil {
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        for pid in DaemonProcessMatcher.parseDaemonAppPIDs(fromPsOutput: text, excluding: getpid()) {
          if !matched.contains(pid) {
            matched.append(pid)
          }
        }
      }
    }
    return matched
  }

  private func hasRunningDaemonProcess() -> Bool {
    !runningDaemonPIDs().isEmpty
  }

  private func hasRequiredPermissions(prompt: Bool) -> Bool {
    var ok = true

    if !CGPreflightListenEventAccess() {
      if prompt {
        _ = CGRequestListenEventAccess()
      }
      ok = false
    }

    let axPromptKey = "AXTrustedCheckOptionPrompt" as CFString
    let axOptions = [axPromptKey: prompt as CFBoolean] as CFDictionary
    if !AXIsProcessTrustedWithOptions(axOptions) {
      ok = false
    }

    return ok
  }

  private init() {
    startMinimized = UserDefaults.standard.bool(forKey: AppSettingKey.startMinimized)
    autoStartDaemon = UserDefaults.standard.bool(forKey: AppSettingKey.autoStartDaemon)
    closeToTray = UserDefaults.standard.bool(forKey: AppSettingKey.closeToTray)
    runAtLogin = Self.currentSystemRunAtLoginState()
    hideDockIcon = UserDefaults.standard.bool(forKey: AppSettingKey.hideDockIcon)
    logInputEvents = UserDefaults.standard.bool(forKey: AppSettingKey.logInputEvents)
    let storedBrightness = UserDefaults.standard.object(forKey: AppSettingKey.startupLightingBrightness) as? Int
    startupLightingBrightness = min(255, max(0, storedBrightness ?? 180))
    let storedEffect = UserDefaults.standard.string(forKey: AppSettingKey.startupLightingEffect) ?? "spectrum"
    startupLightingEffect = TartarusProLightingEffect.fromString(storedEffect)?.rawValue ?? "spectrum"
    startupLightingEffectColor1 = UserDefaults.standard.string(forKey: AppSettingKey.startupLightingEffectColor1) ?? "00FF00"
    startupLightingEffectColor2 = UserDefaults.standard.string(forKey: AppSettingKey.startupLightingEffectColor2) ?? "0000FF"
    let storedSpeed = UserDefaults.standard.object(forKey: AppSettingKey.startupLightingEffectSpeed) as? Int
    startupLightingEffectSpeed = min(255, max(0, storedSpeed ?? 2))
  }

  func applyDockIconVisibility() {
    let policy: NSApplication.ActivationPolicy = hideDockIcon ? .accessory : .regular
    _ = NSApp.setActivationPolicy(policy)
  }

  private static func currentSystemRunAtLoginState() -> Bool {
    if #available(macOS 13.0, *) {
      return SMAppService.mainApp.status == .enabled
    }
    return false
  }

  private func applyRunAtLoginPreference(_ enabled: Bool) {
    guard #available(macOS 13.0, *) else {
      setStatusMessage("Run at login is unavailable on this macOS version.")
      return
    }

    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      syncRunAtLoginFromSystem()
      if enabled && SMAppService.mainApp.status == .requiresApproval {
        setStatusMessage("Approve Gehenna in System Settings > Login Items to run at login.")
      } else {
        setStatusMessage(enabled ? "Run at login enabled." : "Run at login disabled.")
      }
    } catch {
      setStatusMessage("Failed to update run at login: \(error.localizedDescription)")
      syncRunAtLoginFromSystem()
    }
  }

  private func syncRunAtLoginFromSystem() {
    syncingRunAtLogin = true
    runAtLogin = Self.currentSystemRunAtLoginState()
    syncingRunAtLogin = false
  }

  func startAutoRefresh() {
    if workspaceObserver == nil {
      let center = NSWorkspace.shared.notificationCenter
      workspaceObserver = center.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification,
        object: nil,
        queue: .main
      ) { [weak self] notification in
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleId = app.bundleIdentifier else {
          return
        }
        if bundleId != Bundle.main.bundleIdentifier {
          Task { @MainActor in
            self?.lastExternalBundleId = bundleId
            self?.writeActiveBundleId(bundleId)
          }
        }
      }
    }
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
      DispatchQueue.main.async {
        if NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
          self?.refreshLog()
        }
        self?.updateActiveBundleId()
      }
    }
    startStatusSocket()
  }

  func runSeizedDaemon() {
    if !hasRequiredPermissions(prompt: true) {
      setStatusMessage("Grant Input Monitoring + Accessibility for Gehenna, then start daemon again.", forRunningState: false)
      return
    }

    if daemonLaunchTask?.isRunning == true || hasRunningDaemonProcess() {
      setStatusMessage("Daemon already running.", forRunningState: true)
      refreshStatus()
      return
    }

    guard let executableURL = Bundle.main.executableURL else {
      setStatusMessage("Missing app executable.", forRunningState: false)
      return
    }
    let root = repoRoot()
    let workingRoot = runtimeWorkingRoot(from: root)
    let process = Process()
    process.executableURL = executableURL
    process.currentDirectoryURL = workingRoot
    configureDaemonLogging(for: process)
    let args = daemonArguments(seize: true)
    process.arguments = args
    logApp("runSeizedDaemon start binary=\(executableURL.path) cwd=\(workingRoot.path) args=\(args.joined(separator: " "))")
    isStoppingDaemon = false
    process.terminationHandler = { [weak self] task in
      DispatchQueue.main.async {
        self?.logApp("runSeizedDaemon exit status=\(task.terminationStatus)")
        self?.releaseDaemonLoggingHandle()
        if self?.daemonLaunchTask === task {
          self?.daemonLaunchTask = nil
        }
        if task.terminationStatus != 0, self?.isStoppingDaemon == false {
          self?.setStatusMessage("Seized start failed (exit \(task.terminationStatus)); trying non-seized mode.", forRunningState: false)
          self?.runDaemonWithoutSeize()
        }
        self?.refreshStatus()
        self?.refreshLog()
      }
    }

    setStatusMessage("Launching daemon...", forRunningState: false)
    do {
      daemonLaunchTask = process
      try process.run()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
        self?.refreshStatus()
        self?.refreshLog()
      }
    } catch {
      daemonLaunchTask = nil
      releaseDaemonLoggingHandle()
      setStatusMessage("Failed to start daemon: \(error.localizedDescription)", forRunningState: false)
    }
  }

  private func daemonArguments(seize: Bool) -> [String] {
    var args: [String] = [gehennaDaemonModeFlag, "--enable-output"]
    if seize {
      args.append(contentsOf: ["--seize", "--seize-fallback"])
    }
    if logInputEvents {
      args.append("--log-input")
    }
    let brightness = min(255, max(0, startupLightingBrightness))
    args.append(contentsOf: ["--lighting-brightness", "\(brightness)"])
    if let effect = TartarusProLightingEffect.fromString(startupLightingEffect) {
      args.append(contentsOf: ["--lighting-effect", effect.rawValue])
    }
    if let color1 = normalizeColorHex(startupLightingEffectColor1) {
      args.append(contentsOf: ["--lighting-effect-color1", color1])
    }
    if let color2 = normalizeColorHex(startupLightingEffectColor2) {
      args.append(contentsOf: ["--lighting-effect-color2", color2])
    }
    let speed = min(255, max(0, startupLightingEffectSpeed))
    args.append(contentsOf: ["--lighting-effect-speed", "\(speed)"])
    return args
  }

  private func sendDaemonSignal(_ signalNumber: Int32) {
    for pid in runningDaemonPIDs() {
      if kill(pid, signalNumber) != 0 && errno != ESRCH {
        logApp("sendDaemonSignal failed pid=\(pid) signal=\(signalNumber) errno=\(errno)")
      }
    }
  }

  private func runDaemonWithoutSeize() {
    if daemonLaunchTask?.isRunning == true || hasRunningDaemonProcess() {
      setStatusMessage("Daemon already running.", forRunningState: true)
      refreshStatus()
      return
    }

    guard let executableURL = Bundle.main.executableURL else {
      setStatusMessage("Missing app executable.", forRunningState: false)
      return
    }
    let root = repoRoot()
    let workingRoot = runtimeWorkingRoot(from: root)
    let process = Process()
    process.executableURL = executableURL
    process.currentDirectoryURL = workingRoot
    configureDaemonLogging(for: process)
    let args = daemonArguments(seize: false)
    process.arguments = args
    logApp("runDaemonWithoutSeize start binary=\(executableURL.path) cwd=\(workingRoot.path) args=\(args.joined(separator: " "))")
    isStoppingDaemon = false
    process.terminationHandler = { [weak self] task in
      DispatchQueue.main.async {
        self?.logApp("runDaemonWithoutSeize exit status=\(task.terminationStatus)")
        self?.releaseDaemonLoggingHandle()
        if self?.daemonLaunchTask === task {
          self?.daemonLaunchTask = nil
        }
        if task.terminationStatus != 0, self?.isStoppingDaemon == false {
          self?.setStatusMessage("Failed to start daemon in non-seized mode (exit \(task.terminationStatus)).", forRunningState: false)
        }
        self?.refreshStatus()
        self?.refreshLog()
      }
    }

    do {
      daemonLaunchTask = process
      try process.run()
      logApp("runDaemonWithoutSeize launched pid=\(process.processIdentifier)")
      setStatusMessage("Daemon started in non-seized mode.", forRunningState: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        self?.refreshStatus()
        self?.refreshLog()
      }
    } catch {
      releaseDaemonLoggingHandle()
      logApp("runDaemonWithoutSeize failed error=\(error.localizedDescription)")
      setStatusMessage("Fallback start failed: \(error.localizedDescription)", forRunningState: false)
    }
  }

  func stopDaemon() {
    isStoppingDaemon = true
    if let task = daemonLaunchTask, task.isRunning {
      task.terminate()
    }
    if statusReader != nil, daemonPID > 0 {
      _ = kill(daemonPID, SIGTERM)
    }
    sendDaemonSignal(SIGTERM)
    setStatusMessage("Stop signal sent.")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
      self?.refreshStatus()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
      self?.isStoppingDaemon = false
    }
  }

  func restartDaemon() {
    stopDaemon()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
      self?.runSeizedDaemon()
    }
  }

  func reloadConfigs() {
    if statusReader == nil || daemonPID <= 0 || kill(daemonPID, SIGUSR1) != 0 {
      sendDaemonSignal(SIGUSR1)
    }
    setStatusMessage("Reload signal sent.")
  }

  func setStatusMessage(_ message: String, forRunningState runningState: Bool? = nil) {
    statusPresenter.setMessage(message, forRunningState: runningState)
    publish(\.status, statusPresenter.status)
  }

  func refreshStatus(force: Bool = false) {
    startStatusSocket()
    let running = statusReader != nil
    let updatedStatus = statusPresenter.refresh(isRunning: running, pid: daemonPID, force: force)
    publish(\.isRunning, running)
    publish(\.status, updatedStatus)
  }

  private func publish<Value: Equatable>(
    _ field: ReferenceWritableKeyPath<DaemonController, Value>,
    _ value: Value
  ) {
    if self[keyPath: field] != value {
      self[keyPath: field] = value
    }
  }

  private func statusSocketPath() -> String {
    GehennaDaemonShared.statusSocketPath()
  }

  private func startStatusSocket() {
    guard statusReader == nil else { return }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = statusSocketPath()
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

    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    var pidLength = socklen_t(MemoryLayout<pid_t>.size)
    guard connectResult == 0,
          getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &daemonPID, &pidLength) == 0 else {
      close(fd)
      return
    }

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.main)
    var buffer = Data()
    source.setEventHandler { [weak self] in
      var temp = [UInt8](repeating: 0, count: 4096)
      let count = read(fd, &temp, temp.count)
      if count <= 0 {
        self?.resetStatusSocket()
        return
      }
      buffer.append(contentsOf: temp.prefix(count))
      while buffer.count >= 4 {
        let lengthData = buffer.prefix(4)
        let length = lengthData.withUnsafeBytes { ptr -> UInt32 in
          let value = ptr.load(as: UInt32.self)
          return UInt32(bigEndian: value)
        }
        let total = 4 + Int(length)
        if buffer.count < total {
          break
        }
        let payload = buffer.subdata(in: 4..<total)
        buffer.removeSubrange(0..<total)
        if let decoded = try? JSONDecoder().decode(DaemonStatus.self, from: payload) {
          self?.applyStatus(decoded)
        }
      }
    }
    source.setCancelHandler {
      close(fd)
    }
    source.resume()
    statusReader = source
  }

  @MainActor
  private func applyStatus(_ decoded: DaemonStatus) {
    liveState.apply(decoded)
    syncPublishedLiveState()
  }

  @MainActor
  private func resetStatusSocket() {
    statusReader?.cancel()
    statusReader = nil
    daemonPID = 0
    liveState.reset()
    syncPublishedLiveState()
    let updatedStatus = statusPresenter.refresh(isRunning: false, pid: 0)
    publish(\.isRunning, false)
    publish(\.status, updatedStatus)
  }

  @MainActor
  private func syncPublishedLiveState() {
    publish(\.currentLayer, liveState.currentLayer)
    publish(\.deviceConnected, liveState.deviceConnected)
    publish(\.lastEvent, liveState.lastEvent)
    publish(\.profileName, liveState.profileName)
    publish(\.showKeymapPopup, liveState.showKeymapPopup)
  }

  func updateActiveBundleId() {
    guard let app = NSWorkspace.shared.frontmostApplication else {
      publish(\.activeAppStatus, "Active app unavailable.")
      return
    }
    var bundleId = app.bundleIdentifier
    if bundleId == nil, let url = app.bundleURL, let bundle = Bundle(url: url) {
      bundleId = bundle.bundleIdentifier
    }
    let ownBundleId = Bundle.main.bundleIdentifier
    var resolvedId = bundleId
    if resolvedId == ownBundleId {
      if let lastExternalBundleId {
        resolvedId = lastExternalBundleId
      } else {
        publish(\.activeAppStatus, "Active app is Gehenna. Waiting for external app.")
        return
      }
    }
    guard let resolvedId else {
      publish(\.activeAppStatus, "Active app has no bundle id.")
      return
    }
    writeActiveBundleId(resolvedId)
  }

  private func writeActiveBundleId(_ bundleId: String) {
    publish(\.activeBundleId, bundleId)
    sendActiveBundleId(bundleId)
  }

  private func activeAppSocketPath() -> String {
    GehennaDaemonShared.activeAppSocketPath()
  }

  private func sendActiveBundleId(_ bundleId: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      publish(\.activeAppStatus, "Active app socket failed.")
      return
    }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = activeAppSocketPath()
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

    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connectResult == 0 else {
      close(fd)
      publish(\.activeAppStatus, "Daemon not running.")
      return
    }

    let message = ActiveAppMessage(bundleId: bundleId)
    guard let data = try? JSONEncoder().encode(message) else {
      close(fd)
      publish(\.activeAppStatus, "Failed to encode bundle id.")
      return
    }
    _ = data.withUnsafeBytes { ptr in
      write(fd, ptr.baseAddress, data.count)
    }
    close(fd)
    publish(\.activeAppStatus, "Active app sent.")
  }

  func refreshLog() {
    guard let logURL = daemonLogURL() else {
      publish(\.logText, "No log found yet.")
      return
    }
    guard let data = try? Data(contentsOf: logURL),
          let text = String(data: data, encoding: .utf8) else {
      publish(\.logText, "No log found yet.")
      return
    }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let tail = lines.suffix(200).joined(separator: "\n")
    publish(\.logText, tail)
  }

  func clearLog() {
    guard let logURL = daemonLogURL() else {
      setStatusMessage("Failed to clear log: unable to resolve log path.")
      return
    }
    do {
      try Data().write(to: logURL, options: .atomic)
      logText = ""
      setStatusMessage("Log cleared.")
    } catch {
      setStatusMessage("Failed to clear log: \(error.localizedDescription)")
    }
  }

  private func normalizeColorHex(_ raw: String) -> String? {
    guard let color = TartarusProLightingColor.fromHexString(raw) else {
      return nil
    }
    return String(format: "%02X%02X%02X", color.r, color.g, color.b)
  }

  func applyLightingBrightness(_ value: Int) {
    let brightness = min(255, max(0, value))
    startupLightingBrightness = brightness
    sendLightingControl(
      request: DaemonControlRequest(
        command: "lighting",
        staticColorHex: nil,
        brightness: brightness,
        layer: nil,
        effect: nil,
        effectColorHex1: nil,
        effectColorHex2: nil,
        effectSpeed: nil,
        readback: false
      ),
      successPrefix: "Brightness applied"
    )
  }

  func applyLightingEffect(
    _ effect: TartarusProLightingEffect,
    color1Hex: String?,
    color2Hex: String?,
    speed: Int?
  ) {
    let safeSpeed = min(255, max(0, speed ?? 2))
    let normalizedColor1 = color1Hex.flatMap(normalizeColorHex)
    let normalizedColor2 = color2Hex.flatMap(normalizeColorHex)
    startupLightingEffect = effect.rawValue
    if let normalizedColor1 {
      startupLightingEffectColor1 = normalizedColor1
    }
    if let normalizedColor2 {
      startupLightingEffectColor2 = normalizedColor2
    }
    startupLightingEffectSpeed = safeSpeed
    sendLightingControl(
      request: DaemonControlRequest(
        command: "lighting",
        staticColorHex: nil,
        brightness: nil,
        layer: nil,
        effect: effect.rawValue,
        effectColorHex1: normalizedColor1,
        effectColorHex2: normalizedColor2,
        effectSpeed: safeSpeed,
        readback: false
      ),
      successPrefix: "Style applied"
    )
  }

  func lightingDiagnosticsReadback() {
    sendLightingControl(
      request: DaemonControlRequest(
        command: "lighting",
        staticColorHex: nil,
        brightness: nil,
        layer: nil,
        effect: nil,
        effectColorHex1: nil,
        effectColorHex2: nil,
        effectSpeed: nil,
        readback: true
      ),
      successPrefix: "Diagnostics"
    )
  }

  private func controlSocketPath() -> String {
    GehennaDaemonShared.controlSocketPath()
  }

  private func sendLightingControl(request: DaemonControlRequest, successPrefix: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      lightingDiagnostics = "Lighting control socket creation failed."
      return
    }
    defer {
      close(fd)
    }

    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = controlSocketPath()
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

    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connectResult == 0 else {
      lightingDiagnostics = "Daemon lighting socket unavailable."
      return
    }

    guard let payload = try? JSONEncoder().encode(request) else {
      lightingDiagnostics = "Failed to encode lighting request."
      return
    }
    _ = payload.withUnsafeBytes { ptr in
      write(fd, ptr.baseAddress, payload.count)
    }
    shutdown(fd, SHUT_WR)

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = read(fd, &buffer, buffer.count)
      if count > 0 {
        data.append(buffer, count: count)
      } else if count < 0 && errno == EINTR {
        continue
      } else {
        break
      }
    }

    guard let response = try? JSONDecoder().decode(DaemonControlResponse.self, from: data) else {
      lightingDiagnostics = "Lighting response decode failed."
      return
    }

    if response.ok {
      lightingDiagnostics = "\(successPrefix): \(response.message)"
      lightingReadbackHex = response.readbackHex
    } else {
      lightingDiagnostics = "Lighting failed: \(response.message)"
      lightingReadbackHex = nil
    }
  }

}

struct DeviceHeader: View {
  @ObservedObject private var controller = DaemonController.shared

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "square.grid.3x3.fill")
        .font(.title2)
        .foregroundStyle(Color.accentColor)
      Text("Tartarus Pro").font(.title2.bold())
      Spacer()
      if controller.isRunning {
        if let name = controller.profileName {
          Text(name).lineLimit(1).help(name)
        }
        Text("Layer \(controller.currentLayer)").foregroundStyle(.secondary)
        Divider().frame(height: 16)
      }
      Circle()
        .fill(controller.isRunning && controller.deviceConnected ? Color.green : Color.secondary)
        .frame(width: 8, height: 8)
      Text(controller.isRunning ? (controller.deviceConnected ? "Connected" : "Disconnected") : "Daemon stopped")
        .font(.callout.weight(.medium))
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 10)
  }
}

struct ContentView: View {
  private let controller = DaemonController.shared

  var body: some View {
    VStack(spacing: 0) {
      DeviceHeader()
      TabView {
        KeymapView()
          .tabItem { Label("Keymap", systemImage: "keyboard") }
        MacrosView()
          .tabItem { Label("Macros", systemImage: "bolt.horizontal") }
        LightingView()
          .tabItem { Label("Lighting", systemImage: "lightbulb") }
        StatusView()
          .tabItem { Label("Status", systemImage: "waveform.path") }
      }
    }
    .frame(minWidth: 900, idealWidth: 980, minHeight: 660, idealHeight: 700)
    .onAppear {
      controller.startAutoRefresh()
    }
    .onReceive(controller.$showKeymapPopup.dropFirst()) { visible in
      if visible {
        KeymapPopupWindowController.shared.show()
      } else {
        KeymapPopupWindowController.shared.hide()
      }
    }
  }
}

@MainActor
final class KeymapPopupWindowController {
  static let shared = KeymapPopupWindowController()

  private var panel: NSPanel?
  private var hostingView: NSHostingView<KeymapPopupView>?

  private init() {}

  func show() {
    guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    let maxWidth = min(920, screen.visibleFrame.width - 80)
    let maxHeight = min(620, screen.visibleFrame.height - 80)
    let contentRect = NSRect(x: 0, y: 0, width: maxWidth, height: maxHeight)

    if panel == nil {
      let panel = NSPanel(
        contentRect: contentRect,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      panel.isFloatingPanel = true
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.backgroundColor = .clear
      panel.isOpaque = false
      panel.hasShadow = true
      panel.hidesOnDeactivate = false
      panel.ignoresMouseEvents = true

      let host = NSHostingView(rootView: KeymapPopupView(maxWidth: maxWidth, maxHeight: maxHeight))
      let fitting = host.fittingSize
      let width = min(fitting.width, maxWidth)
      let height = min(fitting.height, maxHeight)
      host.frame = NSRect(x: 0, y: 0, width: width, height: height)
      panel.contentView = host
      self.panel = panel
      self.hostingView = host
    } else {
      hostingView?.rootView = KeymapPopupView(maxWidth: maxWidth, maxHeight: maxHeight)
      if let host = hostingView {
        let fitting = host.fittingSize
        let width = min(fitting.width, maxWidth)
        let height = min(fitting.height, maxHeight)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel?.setContentSize(NSSize(width: width, height: height))
      } else {
        panel?.setContentSize(NSSize(width: maxWidth, height: maxHeight))
      }
    }

    if let panel = panel {
      panel.center()
      panel.orderFrontRegardless()
    }
  }

  func hide() {
    panel?.orderOut(nil)
  }
}

private struct PageControls: View {
  @Binding var page: Int
  let count: Int

  var body: some View {
    HStack {
      Button { page -= 1 } label: {
        Label("Previous page", systemImage: "chevron.left")
      }
      .disabled(page == 0)
      Text("\(page + 1) of \(count)").monospacedDigit()
      Button { page += 1 } label: {
        Label("Next page", systemImage: "chevron.right")
      }
      .disabled(page + 1 >= count)
    }
    .labelStyle(.iconOnly)
  }
}

struct StatusView: View {
  @ObservedObject private var controller = DaemonController.shared
  @State private var confirmClear = false
  @State private var logPage = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      GroupBox("Razer Tartarus Pro") {
        VStack(alignment: .leading, spacing: 10) {
          statusRow
          deviceRow
          controls
        }
        .padding(10)
      }
      GroupBox("Preferences") {
        preferences.frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
      DisclosureGroup("Daemon Log") {
        logViewer
      }
      Text("Gehenna \(AppInfo.version)").foregroundStyle(.secondary)
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .alert("Clear the daemon log?", isPresented: $confirmClear) {
      Button("Cancel", role: .cancel) {}
      Button("Clear Log", role: .destructive) { controller.clearLog() }
    } message: {
      Text("This permanently deletes all recorded log entries.")
    }
  }

  private var controls: some View {
    HStack(spacing: 12) {
      Button("Start Daemon") {
        controller.runSeizedDaemon()
      }
      .disabled(controller.isRunning)
      Button("Restart Daemon") {
        controller.restartDaemon()
      }
      .disabled(!controller.isRunning)
      Button("Stop Daemon") {
        controller.stopDaemon()
      }
      .disabled(!controller.isRunning)
      Button("Reload Configs") {
        controller.reloadConfigs()
      }
      .disabled(!controller.isRunning)
      Button("Refresh Status") {
        controller.refreshStatus(force: true)
        controller.refreshLog()
      }
    }
  }

  private var statusRow: some View {
    HStack(spacing: 8) {
      Circle()
        .fill(controller.isRunning ? Color.green : Color.red)
        .frame(width: 10, height: 10)
      Text("Status: \(controller.status)")
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }

  private var deviceRow: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Device: \(controller.deviceConnected ? "Connected" : "Disconnected")")
        Text("Layer: \(controller.currentLayer)")
        if let profile = controller.profileName {
          Text("Profile: \(profile)")
        }
        if let lastEvent = controller.lastEvent {
          Text("Last: \(lastEvent)")
        }
      }
      Spacer()
      VStack(alignment: .trailing, spacing: 4) {
        Text("Active App")
        if let bundleId = controller.activeBundleId {
          Text(bundleId)
        } else {
          Text("Unknown")
        }
        if let status = controller.activeAppStatus {
          Text(status)
        }
      }
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }

  private var preferences: some View {
    VStack(alignment: .leading, spacing: 8) {

      Toggle("Start in system tray", isOn: $controller.startMinimized)
      Toggle("Auto-start daemon on launch", isOn: $controller.autoStartDaemon)
      Toggle("Close button sends to tray", isOn: $controller.closeToTray)
      Toggle("Run at login", isOn: $controller.runAtLogin)
      Toggle("Hide app from Dock", isOn: $controller.hideDockIcon)
      Toggle("Log input events in console", isOn: $controller.logInputEvents)
    }
  }

  private var logViewer: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button("Clear Log…", role: .destructive) { confirmClear = true }
          .disabled(controller.logText.isEmpty)
        Spacer()
        Button("Copy") {
          let pasteboard = NSPasteboard.general
          pasteboard.clearContents()
          pasteboard.setString(controller.logText, forType: .string)
          controller.setStatusMessage("Log copied to clipboard.")
        }
      }
      let lines = controller.logText.components(separatedBy: "\n").flatMap { line -> [String] in
        var rest = line[...]
        var chunks: [String] = []
        repeat {
          chunks.append(String(rest.prefix(100)))
          rest = rest.dropFirst(100)
        } while !rest.isEmpty
        return chunks
      }
      let pages = (lines.count + 5) / 6
      let end = max(0, lines.count - min(logPage, pages - 1) * 6)
      Text(lines.prefix(end).suffix(6).joined(separator: "\n"))
        .textSelection(.enabled)
        .font(.system(.footnote, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.textBackgroundColor))
        .onChange(of: pages) { logPage = min(logPage, $0 - 1) }
      if pages > 1 {
        PageControls(page: $logPage, count: pages)
      }
    }
  }
}

private extension ColorScheme {
  var keypadSurface: Color {
    self == .dark
      ? Color(red: 0.085, green: 0.10, blue: 0.13)
      : Color(red: 0.83, green: 0.85, blue: 0.88)
  }
}

struct LightingView: View {
  @Environment(\.colorScheme) private var colorScheme
  private let controller = DaemonController.shared
  @State private var diagnostics = ""
  @State private var readbackHex: String?
  @State private var liveBrightness = 180.0
  @State private var selectedEffectRaw = TartarusProLightingEffect.spectrum.rawValue
  @State private var liveEffectColor1 = "00FF00"
  @State private var liveEffectColor2 = "0000FF"
  @State private var liveEffectSpeed = 2

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 5) {
        ForEach(0..<20, id: \.self) { index in
          let color = previewColor(index)
          RoundedRectangle(cornerRadius: 5)
            .fill(color.opacity(liveBrightness / 255))
            .shadow(color: color.opacity(liveBrightness / 510), radius: 7)
        }
      }
      .frame(height: 44)
      .padding(18)
      .background(colorScheme.keypadSurface, in: RoundedRectangle(cornerRadius: 14))
      .accessibilityLabel("Lighting color preview")
      GroupBox("Effect") {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 12) {
            Picker("Style", selection: $selectedEffectRaw) {
              ForEach(TartarusProLightingEffect.allCases, id: \.rawValue) { effect in
                Text(effectLabel(effect)).tag(effect.rawValue)
              }
            }
            .pickerStyle(.menu)
            Button("Apply Style") {
              guard let effect = TartarusProLightingEffect.fromString(selectedEffectRaw) else {
                return
              }
              controller.applyLightingEffect(
                effect,
                color1Hex: liveEffectColor1,
                color2Hex: liveEffectColor2,
                speed: liveEffectSpeed
              )
            }
            .disabled((effectUsesPrimaryColor && TartarusProLightingColor.fromHexString(liveEffectColor1) == nil)
              || (effectUsesSecondaryColor && TartarusProLightingColor.fromHexString(liveEffectColor2) == nil))
          }

          if effectUsesPrimaryColor {
            colorRow("Primary", hex: $liveEffectColor1)
          }
          if effectUsesSecondaryColor {
            colorRow("Secondary", hex: $liveEffectColor2)
          }

          if effectUsesSpeed {
            HStack(spacing: 12) {
              Text("Speed")
              Slider(
                value: Binding(
                  get: { Double(liveEffectSpeed) },
                  set: { liveEffectSpeed = Int($0.rounded()) }
                ),
                in: speedRange,
                step: 1
              )
              .frame(width: 220)
              Text("\(liveEffectSpeed)")
                .font(.system(.footnote, design: .monospaced))
                .frame(width: 40, alignment: .trailing)
            }
          }
        }
        .padding(10)
      }
      GroupBox("Brightness") {
        HStack(spacing: 12) {
          Slider(value: $liveBrightness, in: 0...255, step: 1)
            .accessibilityLabel("Brightness")
          Text("\(Int(liveBrightness))")
            .font(.system(.footnote, design: .monospaced))
            .frame(width: 40, alignment: .trailing)
          Button("Apply") {
            controller.applyLightingBrightness(Int(liveBrightness))
          }
        }
      }
      GroupBox {
        HStack {
          Button("Diagnostics") {
            controller.lightingDiagnosticsReadback()
          }
          Spacer()
          if let readback = readbackHex {
            Text("Readback: \(readback)")
              .font(.system(.footnote, design: .monospaced))
              .foregroundStyle(.secondary)
          }
        }

        if !diagnostics.isEmpty {
          Text(diagnostics)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear {
      liveBrightness = Double(controller.startupLightingBrightness)
      selectedEffectRaw = controller.startupLightingEffect
      liveEffectColor1 = controller.startupLightingEffectColor1
      liveEffectColor2 = controller.startupLightingEffectColor2
      liveEffectSpeed = controller.startupLightingEffectSpeed
      clampSpeedForSelectedEffect()
    }
    .onChange(of: selectedEffectRaw) { _ in
      clampSpeedForSelectedEffect()
    }
    .onReceive(controller.$lightingDiagnostics) { diagnostics = $0 }
    .onReceive(controller.$lightingReadbackHex) { readbackHex = $0 }
  }

  private func previewColor(_ index: Int) -> Color {
    if selectedEffect == .off { return .clear }
    if effectUsesPrimaryColor {
      let hex = effectUsesSecondaryColor && index >= 10 ? liveEffectColor2 : liveEffectColor1
      guard let rgb = TartarusProLightingColor.fromHexString(hex) else { return .clear }
      return Color(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }
    let position = selectedEffect == .waveLeft ? 19 - index : index
    return Color(hue: Double(position) / 20, saturation: 0.8, brightness: 1)
  }

  private func colorRow(_ title: String, hex: Binding<String>) -> some View {
    let rgb = TartarusProLightingColor.fromHexString(hex.wrappedValue)
    return HStack {
      ColorPicker(title, selection: Binding(
        get: {
          guard let rgb else { return .clear }
          return Color(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
        },
        set: { color in
          guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
          hex.wrappedValue = [c.redComponent, c.greenComponent, c.blueComponent]
            .map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }
      ), supportsOpacity: false)
      TextField("RRGGBB", text: hex)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("\(title) hex color")
        .frame(width: 96)
      if rgb == nil { Text("Enter six hex digits").foregroundStyle(.red) }
    }
  }

  private func effectLabel(_ effect: TartarusProLightingEffect) -> String {
    switch effect {
    case .off:
      return "Off"
    case .static:
      return "Static"
    case .spectrum:
      return "Spectrum (Rainbow)"
    case .waveLeft:
      return "Wave Left"
    case .waveRight:
      return "Wave Right"
    case .breathingRandom:
      return "Breathing (Random)"
    case .breathingSingle:
      return "Breathing (Single)"
    case .breathingDual:
      return "Breathing (Dual)"
    case .reactive:
      return "Reactive"
    case .starlightRandom:
      return "Starlight (Random)"
    case .starlightSingle:
      return "Starlight (Single)"
    case .starlightDual:
      return "Starlight (Dual)"
    }
  }

  private var selectedEffect: TartarusProLightingEffect {
    TartarusProLightingEffect.fromString(selectedEffectRaw) ?? .spectrum
  }

  private var effectUsesPrimaryColor: Bool {
    switch selectedEffect {
    case .static, .breathingSingle, .breathingDual, .reactive, .starlightSingle, .starlightDual:
      return true
    default:
      return false
    }
  }

  private var effectUsesSecondaryColor: Bool {
    switch selectedEffect {
    case .breathingDual, .starlightDual:
      return true
    default:
      return false
    }
  }

  private var effectUsesSpeed: Bool {
    switch selectedEffect {
    case .reactive, .starlightRandom, .starlightSingle, .starlightDual:
      return true
    default:
      return false
    }
  }

  private var speedRange: ClosedRange<Double> {
    switch selectedEffect {
    case .starlightRandom, .starlightSingle, .starlightDual:
      return 1...3
    case .reactive:
      return 1...4
    default:
      return 1...4
    }
  }

  private func clampSpeedForSelectedEffect() {
    let lower = Int(speedRange.lowerBound.rounded())
    let upper = Int(speedRange.upperBound.rounded())
    liveEffectSpeed = min(max(liveEffectSpeed, lower), upper)
  }

}

private struct KeycapStyle: ButtonStyle {
  @Environment(\.colorScheme) private var colorScheme
  let accent: Color
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    let dark = colorScheme == .dark
    let top = dark ? (hovering ? 0.24 : 0.15) : 1.0
    let bottom = dark ? 0.07 : (hovering ? 0.96 : 0.65)
    return configuration.label
      .foregroundStyle(.primary)
      .background {
        shape.fill(LinearGradient(colors: [.white.opacity(top), .white.opacity(bottom)],
                                  startPoint: .top, endPoint: .bottom))
      }
      .overlay(shape.strokeBorder(hovering ? accent : Color.primary.opacity(dark ? 0.19 : 0.12), lineWidth: 1))
      .shadow(color: .black.opacity(dark ? 0.4 : 0.12), radius: 2, y: 2)
      .offset(y: configuration.isPressed ? 2 : 0)
      .contentShape(shape)
      .onHover { hovering = $0 }
  }
}

struct KeymapView: View {
  @Environment(\.colorScheme) private var colorScheme
  private let controller = DaemonController.shared
  @State private var layoutRows: [[String]] = []
  @State private var mappingStatus = ""
  @State private var profilesStatus = ""
  @State private var profilesConfig: ProfilesConfig?
  @State private var macrosLookup: [UUID: Macro] = [:]
  @State private var selectedProfileId: UUID?
  @State private var selectedLayer = "1"
  private struct KeySelection: Identifiable {
    let id: String
  }

  @State private var editingKey: KeySelection?
  @State private var perAppBundleId = ""
  @State private var perAppStatus: String? = nil
  @State private var showCreateProfile = false
  @State private var newProfileName = ""
  @State private var newProfileBundleId = ""
  @State private var newProfileCloneSelected = true
  @State private var selectedDpadMode: DPadMode = .fourWay

  @State private var editingProfile = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      controls
      if layoutRows.isEmpty {
        Text("Layout unavailable.")
          .foregroundStyle(.secondary)
      } else {
        HStack(alignment: .top, spacing: 18) {
          VStack(alignment: .leading, spacing: 10) {
            Label("Keypad", systemImage: "keyboard").font(.headline)
            ForEach(layoutRows.indices, id: \.self) { rowIndex in
              HStack(spacing: 9) {
                ForEach(layoutRows[rowIndex], id: \.self) { key in
                  keyButton(keyId: key, height: 84)
                }
              }
            }
          }
          Divider().overlay(Color.primary.opacity(0.12))
          VStack(alignment: .leading, spacing: 9) {
            Label("D-Pad", systemImage: "dpad").font(.headline)
            dpadGrid()
            Label("Wheel", systemImage: "computermouse").font(.headline)
              .padding(.top, 4)
            extraInputButton(keyId: "wheel.scroll")
            extraInputButton(keyId: "wheel.up")
            extraInputButton(keyId: "wheel.down")
            extraInputButton(keyId: "wheel.click")
          }
          .frame(minWidth: 222, idealWidth: 260, maxWidth: 294)
          .layoutPriority(-1)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(.primary)
        .tint(keyAccent)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .background(colorScheme.keypadSurface, in: RoundedRectangle(cornerRadius: 16))
      }
      Spacer(minLength: 0)
    }
    .padding(16)
    .onAppear {
      loadMapping()
      loadProfiles()
      loadMacros()
      syncPerAppBundleId()
      syncDpadMode()
    }
    .onChange(of: selectedProfileId) { _ in
      syncPerAppBundleId()
      syncDpadMode()
    }
    .sheet(item: $editingKey) { key in
      KeyActionEditor(
        keyId: key.id.hasPrefix("k") ? "Key " + key.id.dropFirst() : extraInputLabel(key.id),
        action: currentProfile()?.layers[selectedLayer]?[key.id],
        macros: Array(macrosLookup.values).sorted { $0.name < $1.name },
        onSave: { applyAction($0, for: key.id) },
        onCancel: { editingKey = nil }
      )
    }
    .sheet(isPresented: $showCreateProfile) {
      VStack(alignment: .leading, spacing: 12) {
        Text("New Profile")
          .font(.headline)
        TextField("Profile name", text: $newProfileName)
          .textFieldStyle(.roundedBorder)
        TextField("Per-app bundle id (optional)", text: $newProfileBundleId)
          .textFieldStyle(.roundedBorder)
        HStack(spacing: 12) {
          Toggle("Clone from selected profile", isOn: $newProfileCloneSelected)
        }
        HStack(spacing: 12) {
          Button("Use Active App") {
            if let bundleId = controller.activeBundleId {
              newProfileBundleId = bundleId
            }
          }
          Spacer()
          Button("Cancel") {
            showCreateProfile = false
          }
          .keyboardShortcut(.cancelAction)
          Button("Create") {
            createProfile()
            showCreateProfile = false
          }
          .keyboardShortcut(.defaultAction)
          .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(20)
      .frame(width: 420)
    }
  }

  private var keyAccent: Color {
    if colorScheme == .light {
      switch selectedLayer {
      case "2": return Color(red: 0.02, green: 0.39, blue: 0.22)
      case "3": return Color(red: 0.03, green: 0.32, blue: 0.61)
      default: return Color(red: 0.65, green: 0.19, blue: 0.10)
      }
    }
    switch selectedLayer {
    case "2": return Color(red: 0.53, green: 0.94, blue: 0.69)
    case "3": return Color(red: 0.47, green: 0.81, blue: 1)
    default: return Color(red: 1, green: 0.61, blue: 0.51)
    }
  }

  private func keyButton(keyId: String, height: CGFloat) -> some View {
    let action = actionDescription(for: keyId)
    let numbered = keyId.hasPrefix("k")
    let title = numbered ? String(keyId.dropFirst()) : extraInputLabel(keyId).replacingOccurrences(of: "D-Pad ", with: "")
    let name = numbered ? "Key \(title)" : extraInputLabel(keyId)
    return Button {
      editingKey = KeySelection(id: keyId)
    } label: {
      VStack(spacing: 5) {
        Text(title)
          .font(.system(.caption, design: .monospaced).weight(.semibold))
          .foregroundStyle(keyAccent)
          .lineLimit(1)
          .minimumScaleFactor(0.75)
        Text(action)
          .font(.system(size: numbered && action.count < 7 ? 20 : 13, weight: .semibold, design: .rounded))
          .lineLimit(numbered ? 2 : 1)
          .minimumScaleFactor(0.75)
      }
      .padding(.horizontal, 4)
      .frame(maxWidth: .infinity)
      .frame(height: height)
    }
    .buttonStyle(KeycapStyle(accent: keyAccent))
    .help("\(name): \(action)")
    .accessibilityLabel(name)
    .accessibilityValue(action)
  }

  private func extraInputButton(keyId: String) -> some View {
    let action = actionDescription(for: keyId)
    return Button {
      editingKey = KeySelection(id: keyId)
    } label: {
      HStack {
        Text(extraInputLabel(keyId)).font(.callout).foregroundStyle(keyAccent)
        Spacer()
        Text(action).font(.callout.bold()).lineLimit(1)
      }
      .padding(.horizontal, 12)
      .frame(height: 36)
    }
    .buttonStyle(KeycapStyle(accent: keyAccent))
    .help("\(extraInputLabel(keyId)): \(action)")
    .accessibilityLabel(extraInputLabel(keyId))
    .accessibilityValue(action)
  }

  private func dpadGrid() -> some View {
    let showDiagonals = selectedDpadMode == .eightWay
    let rows: [[String?]] = [
      [showDiagonals ? "dpad.up_left" : nil, "dpad.up", showDiagonals ? "dpad.up_right" : nil],
      ["dpad.left", nil, "dpad.right"],
      [showDiagonals ? "dpad.down_left" : nil, "dpad.down", showDiagonals ? "dpad.down_right" : nil]
    ]
    return VStack(spacing: 8) {
      ForEach(0..<rows.count, id: \.self) { row in
        HStack(spacing: 8) {
          ForEach(0..<rows[row].count, id: \.self) { col in
            if let keyId = rows[row][col] {
              keyButton(keyId: keyId, height: 50)
            } else {
              Color.clear.frame(height: 50)
            }
          }
        }
      }
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Picker("Profile", selection: $selectedProfileId) {
          ForEach(profilesConfig?.profiles ?? [], id: \.id) { profile in
            Text(profile.name).tag(Optional(profile.id))
          }
        }
        .help(currentProfile()?.name ?? "Select profile")
        Picker("Layer", selection: $selectedLayer) {
          Text("1").tag("1")
          Text("2").tag("2")
          Text("3").tag("3")
        }
        .pickerStyle(.segmented)
        .frame(width: 170)
        Button("Set Active") {
          setActiveProfile()
        }
        .disabled(selectedProfileId == nil || selectedProfileId == profilesConfig?.activeProfileId)
        Button("Edit Profile…") {
          syncPerAppBundleId()
          perAppStatus = nil
          editingProfile = true
        }
        .disabled(currentProfile() == nil)
      }
      HStack(spacing: 12) {
        Picker("D-Pad", selection: $selectedDpadMode) {
          Text("4-way").tag(DPadMode.fourWay)
          Text("8-way").tag(DPadMode.eightWay)
        }
        .frame(width: 140)
        Button("Save D-Pad") {
          updateDpadMode()
        }
        Spacer()
        Button("New Profile…") {
          newProfileName = ""
          newProfileBundleId = ""
          newProfileCloneSelected = true
          showCreateProfile = true
        }
        Menu("Reload") {
          Button("Load Default Layout") {
            loadMapping()
          }
          Button("Reload Profiles") {
            loadProfiles()
          }
          Button("Reload Macros") {
            loadMacros()
          }
        }
        .fixedSize()
      }
      if !mappingStatus.isEmpty { Text(mappingStatus).foregroundStyle(.red) }
      if !profilesStatus.isEmpty { Text(profilesStatus).foregroundStyle(.secondary) }
    }
    .sheet(isPresented: $editingProfile) {
      VStack(alignment: .leading, spacing: 12) {
        Text(currentProfile()?.name ?? "Edit Profile").font(.headline)
        Text("Per-App Bundle ID")
        TextField("com.adobe.Photoshop", text: $perAppBundleId)
          .textFieldStyle(.roundedBorder)
        HStack {
          Button("Use Active App") {
            if let bundleId = controller.activeBundleId {
              perAppBundleId = bundleId
              perAppStatus = "Using active app."
            } else {
              perAppStatus = "No active app detected."
            }
          }
          Button("Clear") {
            perAppBundleId = ""
            perAppStatus = "Cleared."
          }
          Spacer()
          Button("Cancel") { editingProfile = false }
            .keyboardShortcut(.cancelAction)
          Button("Save") { updatePerAppBundleId() }
            .keyboardShortcut(.defaultAction)
        }
        if let status = perAppStatus {
          Text(status)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(20)
      .frame(width: 480)
    }
  }

  private func loadMapping() {
    let loader = MappingLoader()
    let url = repoRoot().appendingPathComponent("configs/tartarus-pro.windows-default.json")
    do {
      let mapping = try loader.load(from: url)
      layoutRows = mapping.layout.rows
      mappingStatus = ""
    } catch {
      mappingStatus = "Mapping error: \(error.localizedDescription)"
    }
  }

  private func loadProfiles() {
    let loader = ProfilesLoader()
    let url = profilesURL()
    let resolved = ensureProfilesFile(at: url)
    do {
      let config = try loader.load(from: resolved)
      profilesConfig = config
      if selectedProfileId == nil {
        selectedProfileId = config.activeProfileId ?? config.profiles.first?.id
      }
      syncPerAppBundleId()
      profilesStatus = ""
    } catch {
      profilesStatus = "Profiles error: \(error.localizedDescription)"
    }
  }

  private func profilesURL() -> URL {
    let fm = FileManager.default
    if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
        .appendingPathComponent("profiles.json")
      return path
    }
    return repoRoot().appendingPathComponent("configs/profiles.json")
  }

  private func ensureProfilesFile(at url: URL) -> URL {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
      return url
    }
    let fallback = repoRoot().appendingPathComponent("configs/profiles.json")
    if fm.fileExists(atPath: fallback.path) {
      if url.path != fallback.path {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
          try? fm.copyItem(at: fallback, to: url)
        }
        if fm.fileExists(atPath: url.path) {
          return url
        }
      }
      return fallback
    }
    return url
  }

  private func writeProfiles(_ config: ProfilesConfig) -> Bool {
    let url = profilesURL()
    do {
      try ProfilesLoader().save(config, to: url)
      profilesStatus = "Profiles: saved"
      return true
    } catch {
      profilesStatus = "Profiles error: \(error.localizedDescription)"
      return false
    }
  }

  private func currentProfile() -> LayeredProfile? {
    guard let config = profilesConfig else { return nil }
    if let id = selectedProfileId {
      return config.profiles.first { $0.id == id }
    }
    return config.profiles.first
  }

  private func syncPerAppBundleId() {
    guard let profile = currentProfile() else {
      perAppBundleId = ""
      return
    }
    perAppBundleId = profile.perAppBundleId ?? ""
  }

  private func syncDpadMode() {
    guard let profile = currentProfile() else {
      selectedDpadMode = .fourWay
      return
    }
    selectedDpadMode = profile.dpadMode ?? .fourWay
  }

  private func updatePerAppBundleId() {
    guard var config = profilesConfig,
          let selected = selectedProfileId else {
      return
    }
    let trimmed = perAppBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
    let newValue = trimmed.isEmpty ? nil : trimmed
    let updated = config.profiles.map { profile -> LayeredProfile in
      guard profile.id == selected else { return profile }
      return LayeredProfile(
        id: profile.id,
        name: profile.name,
        perAppBundleId: newValue,
        dpadMode: profile.dpadMode,
        layers: profile.layers
      )
    }
    config = ProfilesConfig(
      version: config.version,
      activeProfileId: config.activeProfileId,
      profiles: updated
    )
    guard writeProfiles(config) else {
      perAppStatus = profilesStatus
      return
    }
    profilesConfig = config
    profilesStatus = "Profiles: app link saved"
    editingProfile = false
    controller.reloadConfigs()
  }

  private func updateDpadMode() {
    guard var config = profilesConfig,
          let selected = selectedProfileId else {
      return
    }
    let updated = config.profiles.map { profile -> LayeredProfile in
      guard profile.id == selected else { return profile }
      return LayeredProfile(
        id: profile.id,
        name: profile.name,
        perAppBundleId: profile.perAppBundleId,
        dpadMode: selectedDpadMode,
        layers: profile.layers
      )
    }
    config = ProfilesConfig(
      version: config.version,
      activeProfileId: config.activeProfileId,
      profiles: updated
    )
    guard writeProfiles(config) else { return }
    profilesConfig = config
    profilesStatus = "Profiles: D-Pad saved"
    controller.reloadConfigs()
  }

  private func createProfile() {
    guard var config = profilesConfig else { return }
    let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    let bundleTrimmed = newProfileBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
    let bundle = bundleTrimmed.isEmpty ? nil : bundleTrimmed

    let sourceProfile: LayeredProfile? = {
      if newProfileCloneSelected, let selected = selectedProfileId {
        return config.profiles.first { $0.id == selected }
      }
      return config.profiles.first { $0.name == "Default" } ?? config.profiles.first
    }()

    guard let source = sourceProfile else { return }
    let newProfile = LayeredProfile(
      id: UUID(),
      name: name,
      perAppBundleId: bundle,
      dpadMode: selectedDpadMode,
      layers: source.layers
    )
    config = ProfilesConfig(
      version: config.version,
      activeProfileId: config.activeProfileId,
      profiles: config.profiles + [newProfile]
    )
    guard writeProfiles(config) else { return }
    profilesConfig = config
    selectedProfileId = newProfile.id
    profilesStatus = "Profiles: created"
    controller.reloadConfigs()
  }

  private func loadMacros() {
    let loader = MacroLibraryLoader()
    let url = macrosURL()
    do {
      let library = try loader.load(from: url)
      macrosLookup = library.lookupById()
    } catch {
      // leave lookup empty if missing
    }
  }

  private func macrosURL() -> URL {
    let fm = FileManager.default
    if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
        .appendingPathComponent("macros.json")
      if fm.fileExists(atPath: path.path) {
        return path
      }
    }
    return repoRoot().appendingPathComponent("configs/macros.json")
  }

  private func actionDescription(for keyId: String) -> String {
    guard let profile = currentProfile(),
          let layer = profile.layers[selectedLayer],
          let action = layer[keyId] else {
      return "Unassigned"
    }
    switch action.type {
    case .disabled:
      return "Disabled"
    case .key:
      guard let code = action.keyCode else { return "Unassigned" }
      return HIDKeyMap.bindingName(code, modifiers: action.modifiers ?? [])
    case .macro:
      if let macroId = action.macroId, let macro = macrosLookup[macroId] {
        return "Macro: \(macro.name)"
      }
      return "Macro"
    case .scroll:
      let mult = action.scrollMultiplier ?? 1
      return "Scroll x\(mult)"
    }
  }

  private var extraInputs: [String] {
    let diagonals: [String] = {
      if selectedDpadMode == .eightWay {
        return ["dpad.up_left", "dpad.up_right", "dpad.down_left", "dpad.down_right"]
      }
      return []
    }()
    return [
      "dpad.up",
      "dpad.down",
      "dpad.left",
      "dpad.right",
    ] + diagonals + [
      "wheel.scroll",
      "wheel.up",
      "wheel.down",
      "wheel.click",
    ]
  }

  private func extraInputLabel(_ keyId: String) -> String {
    switch keyId {
    case "dpad.up": return "D-Pad Up"
    case "dpad.down": return "D-Pad Down"
    case "dpad.left": return "D-Pad Left"
    case "dpad.right": return "D-Pad Right"
    case "dpad.up_left": return "D-Pad Up-Left"
    case "dpad.up_right": return "D-Pad Up-Right"
    case "dpad.down_left": return "D-Pad Down-Left"
    case "dpad.down_right": return "D-Pad Down-Right"
    case "wheel.scroll": return "Wheel Scroll"
    case "wheel.up": return "Wheel Up"
    case "wheel.down": return "Wheel Down"
    case "wheel.click": return "Wheel Click"
    default: return keyId
    }
  }

  private func applyAction(_ action: Action, for keyId: String) {
    guard var config = profilesConfig,
          let profileIndex = config.profiles.firstIndex(where: { $0.id == selectedProfileId }) else {
      return
    }
    var profile = config.profiles[profileIndex]
    var layer = profile.layers[selectedLayer] ?? [:]
    layer[keyId] = action
    var layers = profile.layers
    layers[selectedLayer] = layer
    profile = LayeredProfile(
      id: profile.id,
      name: profile.name,
      perAppBundleId: profile.perAppBundleId,
      dpadMode: profile.dpadMode,
      layers: layers
    )
    var profiles = config.profiles
    profiles[profileIndex] = profile
    config = ProfilesConfig(version: config.version, activeProfileId: config.activeProfileId, profiles: profiles)
    guard writeProfiles(config) else { return }
    profilesConfig = config
    DaemonController.shared.reloadConfigs()
    editingKey = nil
  }

  private func setActiveProfile() {
    guard var config = profilesConfig, let selectedProfileId else { return }
    config = ProfilesConfig(version: config.version, activeProfileId: selectedProfileId, profiles: config.profiles)
    guard writeProfiles(config) else { return }
    profilesConfig = config
    DaemonController.shared.reloadConfigs()
    profilesStatus = "Profiles: active updated"
  }
}

struct KeymapPopupView: View {
  let maxWidth: CGFloat
  let maxHeight: CGFloat
  @ObservedObject private var controller = DaemonController.shared
  @State private var layoutRows: [[String]] = []
  @State private var labels: [String: String] = [:]
  @State private var profilesConfig: ProfilesConfig?
  @State private var macrosLookup: [UUID: Macro] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Keymap")
          .font(.title2)
          .bold()
      }
      Text("Profile: \(currentProfile()?.name ?? "Unknown") • Layer \(controller.currentLayer)")
        .foregroundStyle(.secondary)
      if layoutRows.isEmpty {
        Text("No layout loaded.")
          .foregroundStyle(.secondary)
      } else {
        HStack(alignment: .top, spacing: 16) {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(layoutRows.indices, id: \.self) { rowIndex in
              HStack(spacing: 8) {
                ForEach(layoutRows[rowIndex], id: \.self) { key in
                  popupKeyCell(keyId: key)
                }
              }
            }
          }
          VStack(alignment: .leading, spacing: 12) {
            Text("D-Pad")
              .font(.headline)
            popupDpadGrid(showDiagonals: popupShowDiagonals)
            Text("Wheel")
              .font(.headline)
            popupExtraCell(keyId: "wheel.scroll")
            popupExtraCell(keyId: "wheel.up")
            popupExtraCell(keyId: "wheel.down")
            popupExtraCell(keyId: "wheel.click")
          }
        }
      }
    }
    .padding(24)
    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
    .background(
      RoundedRectangle(cornerRadius: 18)
        .fill(.ultraThinMaterial)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 18)
        .stroke(Color.white.opacity(0.2), lineWidth: 1)
    )
    .onAppear {
      loadMapping()
      loadProfiles()
      loadMacros()
    }
  }

  private func loadMapping() {
    let loader = MappingLoader()
    let url = repoRoot().appendingPathComponent("configs/tartarus-pro.windows-default.json")
    if let mapping = try? loader.load(from: url) {
      layoutRows = mapping.layout.rows
      labels = mapping.layout.labels
    }
  }

  private func popupKeyCell(keyId: String, width: CGFloat = 110, height: CGFloat? = nil) -> some View {
    let actionLabel = actionDescription(for: keyId)
    return VStack(spacing: 4) {
      Text(labels[keyId] ?? keyId)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(actionLabel)
        .font(.footnote)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: width, height: height)
    .padding(.vertical, 6)
    .background(Color(.windowBackgroundColor).opacity(0.6))
    .cornerRadius(8)
  }

  private func popupExtraCell(keyId: String) -> some View {
    let actionLabel = actionDescription(for: keyId)
    return HStack {
      Text(extraInputLabel(keyId))
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(actionLabel)
        .font(.footnote)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(minWidth: 200, alignment: .leading)
    .padding(.vertical, 6)
    .padding(.horizontal, 10)
    .background(Color(.windowBackgroundColor).opacity(0.6))
    .cornerRadius(8)
  }

  private var popupShowDiagonals: Bool {
    return currentProfile()?.dpadMode == .eightWay
  }

  private func popupDpadGrid(showDiagonals: Bool) -> some View {
    let rows: [[String?]] = [
      [showDiagonals ? "dpad.up_left" : nil, "dpad.up", showDiagonals ? "dpad.up_right" : nil],
      ["dpad.left", nil, "dpad.right"],
      [showDiagonals ? "dpad.down_left" : nil, "dpad.down", showDiagonals ? "dpad.down_right" : nil]
    ]
    return VStack(spacing: 8) {
      ForEach(0..<rows.count, id: \.self) { row in
        HStack(spacing: 8) {
          ForEach(0..<rows[row].count, id: \.self) { col in
            if let keyId = rows[row][col] {
              popupKeyCell(keyId: keyId, width: 86, height: 50)
            } else {
              Color.clear.frame(width: 86, height: 50)
            }
          }
        }
      }
    }
  }

  private func loadProfiles() {
    let loader = ProfilesLoader()
    let url = profilesURL()
    let resolved = ensureProfilesFile(at: url)
    profilesConfig = try? loader.load(from: resolved)
  }

  private func loadMacros() {
    let loader = MacroLibraryLoader()
    let url = macrosURL()
    if let library = try? loader.load(from: url) {
      macrosLookup = library.lookupById()
    }
  }

  private func profilesURL() -> URL {
    let fm = FileManager.default
    if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
        .appendingPathComponent("profiles.json")
      return path
    }
    return repoRoot().appendingPathComponent("configs/profiles.json")
  }

  private func ensureProfilesFile(at url: URL) -> URL {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
      return url
    }
    let fallback = repoRoot().appendingPathComponent("configs/profiles.json")
    if fm.fileExists(atPath: fallback.path) {
      if url.path != fallback.path {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
          try? fm.copyItem(at: fallback, to: url)
        }
        if fm.fileExists(atPath: url.path) {
          return url
        }
      }
      return fallback
    }
    return url
  }

  private func macrosURL() -> URL {
    let fm = FileManager.default
    if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      let path = appSupport.appendingPathComponent("Gehenna", isDirectory: true)
        .appendingPathComponent("macros.json")
      if fm.fileExists(atPath: path.path) {
        return path
      }
    }
    return repoRoot().appendingPathComponent("configs/macros.json")
  }

  private func currentProfile() -> LayeredProfile? {
    guard let config = profilesConfig else { return nil }
    if let name = controller.profileName,
       let match = config.profiles.first(where: { $0.name == name }) {
      return match
    }
    return resolveProfile(config: config, bundleId: controller.activeBundleId)
  }

  private func actionDescription(for keyId: String) -> String {
    keymapPopupActionDescription(
      profile: currentProfile(),
      layer: controller.currentLayer,
      inputId: keyId,
      macrosLookup: macrosLookup
    )
  }

  private var extraInputs: [String] {
    let diagonals: [String] = popupShowDiagonals
      ? ["dpad.up_left", "dpad.up_right", "dpad.down_left", "dpad.down_right"]
      : []
    return [
      "dpad.up",
      "dpad.down",
      "dpad.left",
      "dpad.right",
    ] + diagonals + [
      "wheel.scroll",
      "wheel.up",
      "wheel.down",
      "wheel.click",
    ]
  }

  private func extraInputLabel(_ keyId: String) -> String {
    switch keyId {
    case "dpad.up": return "D-Pad Up"
    case "dpad.down": return "D-Pad Down"
    case "dpad.left": return "D-Pad Left"
    case "dpad.right": return "D-Pad Right"
    case "dpad.up_left": return "D-Pad Up-Left"
    case "dpad.up_right": return "D-Pad Up-Right"
    case "dpad.down_left": return "D-Pad Down-Left"
    case "dpad.down_right": return "D-Pad Down-Right"
    case "wheel.scroll": return "Wheel Scroll"
    case "wheel.up": return "Wheel Up"
    case "wheel.down": return "Wheel Down"
    case "wheel.click": return "Wheel Click"
    default: return keyId
    }
  }
}

struct KeyActionEditor: View {
  let keyId: String
  @State private var actionType: ActionType
  @State private var keyCodeText: String
  @State private var modifiers: Set<HIDModifier>
  @State private var selectedMacroId: UUID?
  @State private var scrollMultiplierText: String
  let macros: [Macro]
  let onSave: (Action) -> Void
  let onCancel: () -> Void
  @State private var captureMonitor: Any?
  @State private var unsupportedKey = false

  private func stopCapture() {
    if let captureMonitor { NSEvent.removeMonitor(captureMonitor) }
    captureMonitor = nil
  }

  private func startCapture() {
    unsupportedKey = false
    captureMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.window?.isKeyWindow == true else { return event }
      defer { stopCapture() }
      guard event.keyCode != 53 else { return nil }
      guard let usage = HIDKeyMap.usage(forKeyCode: Int(event.keyCode)) else {
        unsupportedKey = true
        return nil
      }
      keyCodeText = String(usage)
      modifiers = []
      let flags = event.modifierFlags
      if flags.contains(.command) {
        modifiers.insert(flags.rawValue & UInt(NX_DEVICERCMDKEYMASK) == 0 ? .leftGUI : .rightGUI)
      }
      if flags.contains(.option) {
        modifiers.insert(flags.rawValue & UInt(NX_DEVICERALTKEYMASK) == 0 ? .leftAlt : .rightAlt)
      }
      if flags.contains(.shift) {
        modifiers.insert(flags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) == 0 ? .leftShift : .rightShift)
      }
      if flags.contains(.control) {
        modifiers.insert(flags.rawValue & UInt(NX_DEVICERCTLKEYMASK) == 0 ? .leftControl : .rightControl)
      }
      return nil
    }
  }

  init(
    keyId: String,
    action: Action?,
    macros: [Macro],
    onSave: @escaping (Action) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.keyId = keyId
    _actionType = State(initialValue: action?.type ?? .disabled)
    _keyCodeText = State(initialValue: action?.keyCode.map(String.init) ?? "")
    _modifiers = State(initialValue: Set(action?.modifiers ?? []))
    _selectedMacroId = State(initialValue: action?.macroId)
    _scrollMultiplierText = State(initialValue: action?.scrollMultiplier.map(String.init) ?? "1")
    self.macros = macros
    self.onSave = onSave
    self.onCancel = onCancel
  }

  private var parsedKeyCode: Int? {
    HIDKeyMap.parseUsage(keyCodeText)
  }

  private var parsedScrollMultiplier: Int? {
    Int(scrollMultiplierText.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private var canSave: Bool {
    switch actionType {
    case .disabled:
      return true
    case .macro:
      return macros.contains { $0.id == selectedMacroId }
    case .key:
      return parsedKeyCode != nil
    case .scroll:
      return parsedScrollMultiplier != nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Edit \(keyId)")
        .font(.title2)
        .bold()
      Picker("Action", selection: $actionType) {
        Text("Key").tag(ActionType.key)
        Text("Macro").tag(ActionType.macro)
        Text("Scroll").tag(ActionType.scroll)
        Text("Disabled").tag(ActionType.disabled)
      }
      .pickerStyle(.segmented)

      if actionType == .key {
        HStack {
          Button(captureMonitor == nil ? "Record Shortcut" : "Press a key… Esc to cancel") {
            if captureMonitor == nil { startCapture() } else { stopCapture() }
          }
          if let code = parsedKeyCode {
            Text(HIDKeyMap.bindingName(code, modifiers: HIDModifier.allCases.filter(modifiers.contains)))
          }
        }
        .onDisappear { stopCapture() }
        if unsupportedKey { Text("Unsupported key. Enter its HID usage below.").foregroundStyle(.red) }
        LabeledContent("HID usage") {
          TextField("0–255", text: $keyCodeText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 96)
        }
        if parsedKeyCode == nil {
          Text("Enter a HID usage (0-255 or 0x00-0xFF).")
            .font(.caption)
            .foregroundStyle(.red)
        }
        Text("Modifiers")
          .font(.headline)
        VStack(alignment: .leading, spacing: 6) {
          ForEach(HIDModifier.allCases, id: \.self) { modifier in
            Toggle(modifier.displayName, isOn: Binding(
              get: { modifiers.contains(modifier) },
              set: { isOn in
                if isOn {
                  modifiers.insert(modifier)
                } else {
                  modifiers.remove(modifier)
                }
              }
            ))
          }
        }
      }
      if actionType == .macro {
        Picker("Macro", selection: $selectedMacroId) {
          Text("Select a macro").tag(UUID?.none)
          ForEach(macros, id: \.id) { macro in
            Text(macro.name).tag(Optional(macro.id))
          }
        }
        .frame(width: 320)
      }
      if actionType == .scroll {
        TextField("Scroll multiplier (per tick)", text: $scrollMultiplierText)
          .textFieldStyle(.roundedBorder)
      }

      HStack(spacing: 12) {
        Spacer()
        Button("Cancel") { onCancel() }
          .keyboardShortcut(.cancelAction)
        Button("Save") {
          let action: Action
          switch actionType {
          case .disabled:
            action = Action(type: .disabled)
          case .key:
            guard let code = parsedKeyCode else {
              return
            }
            action = Action(type: .key, keyCode: code, modifiers: HIDModifier.allCases.filter(modifiers.contains))
          case .macro:
            action = Action(type: .macro, macroId: selectedMacroId)
          case .scroll:
            guard let multiplier = parsedScrollMultiplier else {
              return
            }
            action = Action(type: .scroll, scrollMultiplier: multiplier)
          }
          onSave(action)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canSave)
      }
    }
    .padding(24)
    .frame(minWidth: 420, minHeight: 360)
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      stopCapture()
    }
  }
}

@MainActor
final class MacroRecorder: ObservableObject {
  @Published private(set) var isRecording = false
  @Published private(set) var steps: [MacroStep] = []

  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var lastTimestamp: CFAbsoluteTime?
  private static let injectorSourceTag: Int64 = 0x4745484E

  func start() -> Bool {
    guard !isRecording else { return true }
    steps = []
    lastTimestamp = nil

    let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
    let callback: CGEventTapCallBack = { _, type, event, refcon in
      guard let refcon else { return Unmanaged.passUnretained(event) }
      let recorder = Unmanaged<MacroRecorder>.fromOpaque(refcon).takeUnretainedValue()
      return recorder.handle(type: type, event: event)
    }

    let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
    tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap,
      place: .headInsertEventTap,
      options: .defaultTap,
      eventsOfInterest: CGEventMask(mask),
      callback: callback,
      userInfo: refcon
    )

    guard let tap else { return false }
    source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    if let source {
      CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    }
    CGEvent.tapEnable(tap: tap, enable: true)
    isRecording = true
    return true
  }

  func stop() {
    guard isRecording else { return }
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
    }
    if let source {
      CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
    }
    tap = nil
    source = nil
    isRecording = false
  }

  func clear() {
    steps = []
    lastTimestamp = nil
  }

  private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      return Unmanaged.passUnretained(event)
    }

    guard isRecording else {
      return Unmanaged.passUnretained(event)
    }

    if type != .keyDown && type != .keyUp {
      return Unmanaged.passUnretained(event)
    }

    let sourceTag = event.getIntegerValueField(.eventSourceUserData)
    if sourceTag == MacroRecorder.injectorSourceTag {
      return Unmanaged.passUnretained(event)
    }

    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    if isRepeat && type == .keyDown {
      return Unmanaged.passUnretained(event)
    }

    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    guard let usage = HIDKeyMap.usage(forKeyCode: keyCode) else {
      return Unmanaged.passUnretained(event)
    }

    if usage >= 0xE0 && usage <= 0xE7 {
      return Unmanaged.passUnretained(event)
    }

    let now = CFAbsoluteTimeGetCurrent()
    if let last = lastTimestamp {
      let delayMs = Int(((now - last) * 1000).rounded())
      if delayMs > 0 {
        steps.append(MacroStep(type: .delay, delayMs: delayMs))
      }
    }
    lastTimestamp = now

    let modifiers = normalizedModifiers(modifiersFromFlags(event.flags))
    let stepType: MacroStepType = (type == .keyDown) ? .keyDown : .keyUp
    steps.append(MacroStep(type: stepType, keyCode: usage, modifiers: modifiers.isEmpty ? nil : modifiers))
    return Unmanaged.passUnretained(event)
  }

  private func modifiersFromFlags(_ flags: CGEventFlags) -> [HIDModifier] {
    var modifiers: [HIDModifier] = []
    if flags.contains(.maskControl) { modifiers.append(.leftControl) }
    if flags.contains(.maskShift) { modifiers.append(.leftShift) }
    if flags.contains(.maskAlternate) { modifiers.append(.leftAlt) }
    if flags.contains(.maskCommand) { modifiers.append(.leftGUI) }
    return modifiers
  }

  private func normalizedModifiers(_ modifiers: [HIDModifier]) -> [HIDModifier] {
    let order: [HIDModifier] = [
      .leftControl,
      .leftShift,
      .leftAlt,
      .leftGUI,
      .rightControl,
      .rightShift,
      .rightAlt,
      .rightGUI
    ]
    return modifiers.sorted {
      (order.firstIndex(of: $0) ?? Int.max) < (order.firstIndex(of: $1) ?? Int.max)
    }
  }
}

private struct MacroDeletePrompt: Identifiable {
  let id: UUID
  let name: String
}

private struct GroupDeletePrompt: Identifiable {
  let id: String
  let name: String

  init(name: String) {
    id = name
    self.name = name
  }
}

private struct EditableMacroStep: Identifiable {
  let id = UUID()
  var type: MacroStepType
  var keyCodeText: String
  var modifiersSelection: Set<HIDModifier>
  var delayMsText: String
  var pairedKeyUp: Bool

  init(step: MacroStep, pairedKeyUp: Bool = false) {
    type = step.type
    keyCodeText = step.keyCode.map(String.init) ?? "4"
    modifiersSelection = Set(step.modifiers ?? [])
    delayMsText = String(step.delayMs ?? 0)
    self.pairedKeyUp = pairedKeyUp
  }

  var parsedUsage: Int? {
    HIDKeyMap.parseUsage(keyCodeText)
  }

  var parsedDelayMs: Int? {
    let trimmed = delayMsText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(trimmed) else {
      return nil
    }
    return value
  }

  var isValid: Bool {
    switch type {
    case .delay:
      return parsedDelayMs != nil
    case .keyDown, .keyUp:
      return parsedUsage != nil
    }
  }

  func toMacroStep() -> MacroStep? {
    switch type {
    case .delay:
      guard let delay = parsedDelayMs else {
        return nil
      }
      return MacroStep(type: .delay, delayMs: delay)
    case .keyDown, .keyUp:
      guard let usage = parsedUsage else {
        return nil
      }
      let orderedModifiers = modifiersSelection.sorted {
        (modifierOrder.firstIndex(of: $0) ?? Int.max) < (modifierOrder.firstIndex(of: $1) ?? Int.max)
      }
      return MacroStep(
        type: type,
        keyCode: usage,
        modifiers: orderedModifiers.isEmpty ? nil : orderedModifiers
      )
    }
  }

  private var modifierOrder: [HIDModifier] {
    [.leftControl, .leftShift, .leftAlt, .leftGUI, .rightControl, .rightShift, .rightAlt, .rightGUI]
  }

  func keySignatureMatches(_ other: EditableMacroStep) -> Bool {
    guard modifiersSelection == other.modifiersSelection else {
      return false
    }
    if let lhs = parsedUsage, let rhs = other.parsedUsage {
      return lhs == rhs
    }
    return keyCodeText.trimmingCharacters(in: .whitespacesAndNewlines)
      == other.keyCodeText.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct MacroEditor: View {
  let macro: Macro
  let availableGroups: [String]
  let onSave: (Macro) -> Void
  let onCancel: () -> Void

  @State private var name: String
  @State private var selectedGroup: String?
  @State private var splitKeyEvents: Bool
  @State private var stepPage = 0
  @State private var priorStepCount = 0
  @State private var steps: [EditableMacroStep]

  init(
    macro: Macro,
    availableGroups: [String],
    onSave: @escaping (Macro) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.macro = macro
    self.availableGroups = availableGroups
    self.onSave = onSave
    self.onCancel = onCancel
    _name = State(initialValue: macro.name)
    _selectedGroup = State(initialValue: macro.group)
    _splitKeyEvents = State(initialValue: macro.splitKeyEvents)
    _steps = State(
      initialValue: macro.splitKeyEvents
        ? macro.steps.map { EditableMacroStep(step: $0) }
        : MacroEditor.compressEditableSteps(macro.steps.map { EditableMacroStep(step: $0) })
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Macro Name").font(.headline)
      TextField("Macro name", text: $name)
        .textFieldStyle(.roundedBorder)
      Picker("Group", selection: $selectedGroup) {
        Text("Ungrouped").tag(String?.none)
        ForEach(availableGroups, id: \.self) { group in
          Text(group).tag(Optional(group))
        }
      }
      .pickerStyle(.menu)
      Toggle("Split key down/up steps", isOn: $splitKeyEvents)
        .toggleStyle(.switch)
        .onChange(of: splitKeyEvents) { enabled in
          steps = enabled ? expandEditableSteps(steps) : Self.compressEditableSteps(steps)
        }

      if steps.isEmpty {
        Text("No steps in this macro.")
          .foregroundStyle(.secondary)
      } else {
        ForEach(Array(steps.indices.dropFirst(stepPage * 3).prefix(3)), id: \.self) { index in
          macroStepRow(index: index)
        }
        if steps.count > 3 {
          PageControls(page: $stepPage, count: (steps.count + 2) / 3)
        }
      }

      HStack(spacing: 12) {
        if splitKeyEvents {
          Button("Add Key Down") {
            steps.append(
              EditableMacroStep(
                step: MacroStep(type: .keyDown, keyCode: 4, modifiers: nil)
              )
            )
          }
          Button("Add Key Up") {
            steps.append(
              EditableMacroStep(
                step: MacroStep(type: .keyUp, keyCode: 4, modifiers: nil)
              )
            )
          }
        } else {
          Button("Add Key Tap") {
            steps.append(
              EditableMacroStep(
                step: MacroStep(type: .keyDown, keyCode: 4, modifiers: nil),
                pairedKeyUp: true
              )
            )
          }
        }
        Button("Add Delay Step") {
          steps.append(
            EditableMacroStep(
              step: MacroStep(type: .delay, delayMs: 100)
            )
          )
        }
      }
      HStack {
        Spacer()
        Button("Cancel") {
          onCancel()
        }
        .keyboardShortcut(.cancelAction)
        Button("Save") {
          let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmedName.isEmpty, let rebuiltSteps = rebuiltMacroSteps() else {
            return
          }
          onSave(
            Macro(
              id: macro.id,
              name: trimmedName,
              group: selectedGroup,
              splitKeyEvents: splitKeyEvents,
              steps: rebuiltSteps
            )
          )
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canSave)
      }
    }
    .padding(12)
    .frame(minWidth: 440, maxHeight: .infinity, alignment: .topLeading)
    .onAppear { priorStepCount = steps.count }
    .onChange(of: steps.count) { count in
      let last = max(0, count - 1) / 3
      stepPage = count > priorStepCount ? last : min(last, stepPage)
      priorStepCount = count
    }
  }

  private func macroStepRow(index: Int) -> some View {
    HStack(spacing: 6) {
      Text("\(index + 1).")
        .font(.system(.footnote, design: .monospaced))
        .frame(width: 28, alignment: .trailing)
      stepDetails(index: index)
      Spacer()
      Menu {
        Button("Move Up") { moveStep(from: index, to: index - 1) }
          .disabled(index == 0)
        Button("Move Down") { moveStep(from: index, to: index + 1) }
          .disabled(index >= steps.count - 1)
        Button("Delete", role: .destructive) { steps.remove(at: index) }
      } label: {
        Label("Step actions", systemImage: "ellipsis.circle")
      }
      .labelStyle(.iconOnly)
      .fixedSize()
      .help("Move or delete step")
    }
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private func stepDetails(index: Int) -> some View {
    let step = steps[index]
    switch step.type {
    case .delay:
      Text("Delay")
        .frame(width: 70, alignment: .leading)
      TextField(
        "ms",
        text: Binding(
          get: { steps[index].delayMsText },
          set: { steps[index].delayMsText = $0 }
        )
      )
      .textFieldStyle(.roundedBorder)
      .frame(width: 72)
      Text("ms")
        .foregroundStyle(.secondary)
      if steps[index].parsedDelayMs == nil {
        Text("Invalid")
          .foregroundStyle(.red)
          .font(.system(.footnote, design: .monospaced))
      }
    case .keyDown, .keyUp:
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(keyStepLabel(step))
            .frame(width: 70, alignment: .leading)
          Text("Usage")
            .foregroundStyle(.secondary)
          TextField(
            "HID",
            text: Binding(
              get: { steps[index].keyCodeText },
              set: { steps[index].keyCodeText = $0 }
            )
          )
          .textFieldStyle(.roundedBorder)
          .frame(width: 56)
          if let usage = steps[index].parsedUsage {
            Text(HIDKeyMap.bindingName(usage, modifiers: []))
              .foregroundStyle(.secondary)
              .font(.system(.footnote, design: .monospaced))
          } else {
            Text("Invalid")
              .foregroundStyle(.red)
              .font(.system(.footnote, design: .monospaced))
          }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], alignment: .leading) {
          ForEach(HIDModifier.allCases, id: \.self) { modifier in
            Toggle(modifier.displayName, isOn: Binding(
              get: { steps[index].modifiersSelection.contains(modifier) },
              set: { isOn in
                if isOn {
                  steps[index].modifiersSelection.insert(modifier)
                } else {
                  steps[index].modifiersSelection.remove(modifier)
                }
              }
            ))
            .help(shortModifierName(modifier))
            .toggleStyle(.button)
            .controlSize(.small)
          }
        }
      }
    }
  }

  private var canSave: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && steps.allSatisfy(\.isValid)
  }

  private func keyStepLabel(_ step: EditableMacroStep) -> String {
    if !splitKeyEvents, step.type == .keyDown, step.pairedKeyUp {
      return "Key Tap"
    }
    return step.type == .keyDown ? "Key Down" : "Key Up"
  }

  private func rebuiltMacroSteps() -> [MacroStep]? {
    if splitKeyEvents {
      var rebuilt: [MacroStep] = []
      for step in steps {
        guard let built = step.toMacroStep() else {
          return nil
        }
        rebuilt.append(built)
      }
      return rebuilt
    }
    var rebuilt: [MacroStep] = []
    for step in steps {
      switch step.type {
      case .delay:
        guard let built = step.toMacroStep() else {
          return nil
        }
        rebuilt.append(built)
      case .keyUp:
        guard let built = step.toMacroStep() else {
          return nil
        }
        rebuilt.append(built)
      case .keyDown:
        guard let down = step.toMacroStep() else {
          return nil
        }
        rebuilt.append(down)
        if step.pairedKeyUp {
          rebuilt.append(
            MacroStep(
              type: .keyUp,
              keyCode: down.keyCode,
              modifiers: down.modifiers
            )
          )
        }
      }
    }
    return rebuilt
  }

  private func expandEditableSteps(_ source: [EditableMacroStep]) -> [EditableMacroStep] {
    var expanded: [EditableMacroStep] = []
    for step in source {
      if step.type == .keyDown && step.pairedKeyUp {
        var down = step
        down.pairedKeyUp = false
        expanded.append(down)
        var up = EditableMacroStep(
          step: MacroStep(
            type: .keyUp,
            keyCode: step.parsedUsage,
            modifiers: Array(step.modifiersSelection)
          )
        )
        up.keyCodeText = step.keyCodeText
        expanded.append(up)
      } else {
        var copy = step
        copy.pairedKeyUp = false
        expanded.append(copy)
      }
    }
    return expanded
  }

  private static func compressEditableSteps(_ source: [EditableMacroStep]) -> [EditableMacroStep] {
    var compressed: [EditableMacroStep] = []
    var index = 0
    while index < source.count {
      var current = source[index]
      if current.type == .keyDown, index + 1 < source.count {
        let next = source[index + 1]
        if next.type == .keyUp, current.keySignatureMatches(next) {
          current.pairedKeyUp = true
          compressed.append(current)
          index += 2
          continue
        }
      }
      current.pairedKeyUp = false
      compressed.append(current)
      index += 1
    }
    return compressed
  }

  private func moveStep(from source: Int, to destination: Int) {
    guard source != destination, destination >= 0, destination < steps.count else {
      return
    }
    let step = steps.remove(at: source)
    steps.insert(step, at: destination)
    stepPage = destination / 3
  }

  private func shortModifierName(_ modifier: HIDModifier) -> String {
    switch modifier {
    case .leftControl: return "LCtrl"
    case .leftShift: return "LShift"
    case .leftAlt: return "LAlt"
    case .leftGUI: return "LCmd"
    case .rightControl: return "RCtrl"
    case .rightShift: return "RShift"
    case .rightAlt: return "RAlt"
    case .rightGUI: return "RCmd"
    }
  }
}

struct MacrosView: View {
  @StateObject private var recorder = MacroRecorder()
  @State private var macros: [Macro] = []
  @State private var groups: [String] = []
  @State private var status = ""
  @State private var showSaveSheet = false
  @State private var confirmDiscard = false
  @State private var newMacroName = ""
  @State private var showCreateGroupSheet = false
  @State private var newGroupName = ""
  @State private var editingMacro: Macro?
  @State private var deletePrompt: MacroDeletePrompt? = nil
  @State private var groupDeletePrompt: GroupDeletePrompt? = nil
  @State private var libraryGroup: String?
  @State private var libraryPage = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Button("Reload Macros") {
          loadMacros()
        }
        Button("New Group") {
          newGroupName = ""
          showCreateGroupSheet = true
        }
        if recorder.isRecording {
          Button("Stop Recording") {
            stopRecording()
          }
        } else {
          Button {
            startRecording()
          } label: {
            Label("Start Recording", systemImage: "record.circle")
          }
          .buttonStyle(.borderedProminent)
        }
        Text(status)
          .foregroundStyle(.secondary)
      }
      .disabled(editingMacro != nil)
      if recorder.isRecording {
        Text("Recording... \(recorder.steps.count) steps captured")
          .foregroundStyle(.secondary)
      }
      if macros.isEmpty && groups.isEmpty {
        Text("Record a macro or create a group to get started.")
          .foregroundStyle(.secondary)
        Spacer()
      } else {
        HSplitView {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Picker("Group", selection: $libraryGroup) {
                Text("Ungrouped (\(ungroupedMacros.count))").tag(String?.none)
                ForEach(groups, id: \.self) { group in
                  Text("\(group) (\(groupedMacros(group).count))").tag(Optional(group))
                }
              }
              .onChange(of: libraryGroup) { _ in libraryPage = 0 }
              if let group = libraryGroup {
                Button(role: .destructive) {
                  groupDeletePrompt = GroupDeletePrompt(name: group)
                } label: {
                  Label("Remove group", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help("Remove group and keep its macros")
              }
            }
            let items = libraryGroup.map(groupedMacros) ?? ungroupedMacros
            let pages = max(1, (items.count + 6) / 7)
            if items.isEmpty {
              Text("No macros in this group.").foregroundStyle(.secondary)
            }
            ForEach(items.dropFirst(min(libraryPage, pages - 1) * 7).prefix(7), id: \.id) { macro in
              Divider()
              macroRow(macro)
            }
            Spacer()
            if pages > 1 {
              PageControls(page: $libraryPage, count: pages)
            }
          }
          .padding(12)
          .background(Color(.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
          .frame(minWidth: 260, idealWidth: 320, maxWidth: editingMacro == nil ? .infinity : 360)
          .onChange(of: macros.count) { _ in libraryPage = 0 }
          .disabled(editingMacro != nil || recorder.isRecording)
          if let macro = editingMacro {
            MacroEditor(
              macro: macro,
              availableGroups: groups,
              onSave: saveEditedMacro,
              onCancel: {
                editingMacro = nil
              }
            )
          }
        }
      }
    }
    .padding(16)
    .onAppear {
      if editingMacro == nil { loadMacros() }
    }
    .sheet(isPresented: $showSaveSheet) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Save Macro")
          .font(.headline)
        if status.hasPrefix("Failed") { Text(status).foregroundStyle(.red) }
        TextField("Macro name", text: $newMacroName)
          .textFieldStyle(.roundedBorder)
        HStack(spacing: 12) {
          Button("Discard…", role: .destructive) { confirmDiscard = true }
            .keyboardShortcut(.cancelAction)
            .alert("Discard this recording?", isPresented: $confirmDiscard) {
              Button("Keep Editing", role: .cancel) {}
              Button("Discard", role: .destructive) {
                showSaveSheet = false
                recorder.clear()
              }
            }
          Spacer()
          Button("Save") {
            saveRecordedMacro()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(newMacroName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(20)
      .frame(width: 420)
      .interactiveDismissDisabled()
    }
    .sheet(isPresented: $showCreateGroupSheet) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Create Group")
          .font(.headline)
        TextField("Group name", text: $newGroupName)
          .textFieldStyle(.roundedBorder)
        HStack(spacing: 12) {
          Button("Cancel") {
            showCreateGroupSheet = false
          }
          .keyboardShortcut(.cancelAction)
          Spacer()
          Button("Create") {
            createGroup()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(20)
      .frame(width: 420)
    }

    .alert(item: $deletePrompt) { prompt in
      Alert(
        title: Text("Delete Macro"),
        message: Text("Delete '\(prompt.name)'? This cannot be undone."),
        primaryButton: .destructive(Text("Delete")) {
          deleteMacro(id: prompt.id, name: prompt.name)
        },
        secondaryButton: .cancel()
      )
    }
    .alert(item: $groupDeletePrompt) { prompt in
      Alert(
        title: Text("Remove Group"),
        message: Text("Remove group '\(prompt.name)'? Macros in this group will become ungrouped."),
        primaryButton: .destructive(Text("Remove")) {
          deleteGroup(name: prompt.name)
        },
        secondaryButton: .cancel()
      )
    }
  }

  private func loadMacros() {
    let loader = MacroLibraryLoader()
    let url = ensureMacrosFile(at: macrosURL())
    do {
      let library = try loader.load(from: url)
      let normalized = normalizedState(macros: library.macros, groups: library.groups)
      macros = normalized.macros
      groups = normalized.groups
      if libraryGroup.map(groups.contains) != true {
        libraryGroup = ungroupedMacros.isEmpty ? groups.first : nil
      }
      libraryPage = 0
      status = ""
    } catch {
      status = "Failed: \(error.localizedDescription)"
    }
  }

  private func startRecording() {
    if recorder.start() {
      status = "Recording started."
    } else {
      status = "Failed to start recording. Enable Accessibility access."
    }
  }

  private func stopRecording() {
    recorder.stop()
    if recorder.steps.isEmpty {
      status = "No input recorded."
    } else {
      newMacroName = "Recorded Macro \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short))"
      showSaveSheet = true
    }
  }

  private func saveRecordedMacro() {
    let name = newMacroName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    let macro = Macro(id: UUID(), name: name, group: nil, steps: recorder.steps)
    guard persistLibrary(
      macros: macros + [macro],
      groups: groups,
      successMessage: "Saved macro: \(name)"
    ) else { return }
    showSaveSheet = false
    recorder.clear()
  }

  private func saveEditedMacro(_ macro: Macro) {
    var updatedMacros = macros
    if let index = updatedMacros.firstIndex(where: { $0.id == macro.id }) {
      updatedMacros[index] = macro
    } else {
      updatedMacros.append(macro)
    }
    if persistLibrary(
      macros: updatedMacros,
      groups: groups,
      successMessage: "Updated macro: \(macro.name)"
    ) {
      editingMacro = nil
    }
  }

  private func deleteMacro(id: UUID, name: String) {
    let updatedMacros = macros.filter { $0.id != id }
    persistLibrary(
      macros: updatedMacros,
      groups: groups,
      successMessage: "Deleted macro: \(name)"
    )
  }

  private func createGroup() {
    guard let group = normalizedGroupName(newGroupName) else {
      return
    }
    if groups.contains(where: { $0.localizedCaseInsensitiveCompare(group) == .orderedSame }) {
      status = "Group already exists: \(group)"
      showCreateGroupSheet = false
      return
    }
    persistLibrary(
      macros: macros,
      groups: groups + [group],
      successMessage: "Created group: \(group)"
    )
    if groups.contains(group) { libraryGroup = group }
    showCreateGroupSheet = false
  }

  private func deleteGroup(name: String) {
    let updatedMacros = macros.map { macro in
      if macro.group?.localizedCaseInsensitiveCompare(name) == .orderedSame {
        return Macro(
          id: macro.id,
          name: macro.name,
          group: nil,
          splitKeyEvents: macro.splitKeyEvents,
          steps: macro.steps
        )
      }
      return macro
    }
    let updatedGroups = groups.filter { $0.localizedCaseInsensitiveCompare(name) != .orderedSame }
    persistLibrary(
      macros: updatedMacros,
      groups: updatedGroups,
      successMessage: "Removed group: \(name)"
    )
  }

  @discardableResult
  private func persistLibrary(macros: [Macro], groups: [String], successMessage: String) -> Bool {
    let url = ensureMacrosFile(at: macrosURL())
    let normalized = normalizedState(macros: macros, groups: groups)
    do {
      let library = MacroLibrary(macros: normalized.macros, groups: normalized.groups)
      try writeMacros(library, to: url)
      self.macros = normalized.macros
      self.groups = normalized.groups
      if let group = libraryGroup, !self.groups.contains(group) { libraryGroup = nil }
      DaemonController.shared.reloadConfigs()
      status = successMessage
      return true
    } catch {
      status = "Failed to write macros: \(error.localizedDescription)"
      return false
    }
  }

  private func normalizedState(macros: [Macro], groups: [String]) -> (macros: [Macro], groups: [String]) {
    let normalizedMacros = macros.map { macro in
      Macro(
        id: macro.id,
        name: macro.name.trimmingCharacters(in: .whitespacesAndNewlines),
        group: normalizedGroupName(macro.group),
        splitKeyEvents: macro.splitKeyEvents,
        steps: macro.steps
      )
    }
    let normalizedGroups = normalizeGroups(explicit: groups, macros: normalizedMacros)
    return (normalizedMacros, normalizedGroups)
  }

  private func normalizeGroups(explicit: [String], macros: [Macro]) -> [String] {
    var set = Set<String>()
    for group in explicit {
      if let normalized = normalizedGroupName(group) {
        set.insert(normalized)
      }
    }
    for macro in macros {
      if let normalized = normalizedGroupName(macro.group) {
        set.insert(normalized)
      }
    }
    return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  private func normalizedGroupName(_ value: String?) -> String? {
    guard let value else {
      return nil
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private func groupedMacros(_ group: String) -> [Macro] {
    macros
      .filter { $0.group?.localizedCaseInsensitiveCompare(group) == .orderedSame }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  private var ungroupedMacros: [Macro] {
    macros
      .filter { normalizedGroupName($0.group) == nil }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  @ViewBuilder
  private func macroRow(_ macro: Macro) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(macro.name)
          .font(.headline)
          .lineLimit(2)
          .help(macro.name)
        Text("\(macro.steps.count) steps")
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button {
        editingMacro = macro
      } label: {
        Label("Edit", systemImage: "pencil")
      }
      .help("Edit " + macro.name)
      .accessibilityLabel("Edit " + macro.name)
      Button(role: .destructive) {
        deletePrompt = MacroDeletePrompt(id: macro.id, name: macro.name)
      } label: {
        Label("Delete", systemImage: "trash")
      }
      .help("Delete " + macro.name)
      .accessibilityLabel("Delete " + macro.name)
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
  }

  private func macrosURL() -> URL {
    let fm = FileManager.default
    if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      return appSupport.appendingPathComponent("Gehenna", isDirectory: true)
        .appendingPathComponent("macros.json")
    }
    return repoRoot().appendingPathComponent("configs/macros.json")
  }

  private func ensureMacrosFile(at url: URL) -> URL {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
      return url
    }
    let fallback = repoRoot().appendingPathComponent("configs/macros.json")
    if fm.fileExists(atPath: fallback.path) {
      if url.path != fallback.path {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
          try? fm.copyItem(at: fallback, to: url)
        }
        if fm.fileExists(atPath: url.path) {
          return url
        }
      }
      return fallback
    }
    return url
  }

  private func writeMacros(_ library: MacroLibrary, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(library)
    try data.write(to: url, options: .atomic)
  }
}

private func repoRoot() -> URL {
  func candidateScore(_ root: URL) -> Int {
    let fm = FileManager.default
    let hasConfigs = fm.fileExists(atPath: root.appendingPathComponent("configs").path)
    let hasScripts = fm.fileExists(atPath: root.appendingPathComponent("scripts").path)
    if hasConfigs && hasScripts {
      return 3
    }
    if hasConfigs {
      return 2
    }
    if hasScripts {
      return 1
    }
    return 0
  }

  func bestLayout(at root: URL) -> (URL, Int) {
    var best = (root, candidateScore(root))
    let resources = root.appendingPathComponent("Resources", isDirectory: true)
    let resourcesScore = candidateScore(resources)
    if resourcesScore > best.1 {
      best = (resources, resourcesScore)
    }
    return best
  }

  var bestFound: (URL, Int)? = nil
  if let execPath = Bundle.main.executableURL {
    var current = execPath.deletingLastPathComponent()
    for _ in 0..<8 {
      let candidate = bestLayout(at: current)
      if candidate.1 == 3 {
        return candidate.0
      }
      if let existing = bestFound {
        if candidate.1 > existing.1 {
          bestFound = candidate
        }
      } else if candidate.1 > 0 {
        bestFound = candidate
      }
      current = current.deletingLastPathComponent()
    }
  }

  let fileRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
  let fileCandidate = bestLayout(at: fileRoot)
  if fileCandidate.1 == 3 {
    return fileCandidate.0
  }
  if let existing = bestFound {
    if fileCandidate.1 > existing.1 {
      bestFound = fileCandidate
    }
  } else if fileCandidate.1 > 0 {
    bestFound = fileCandidate
  }
  if let bestFound {
    return bestFound.0
  }

  return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}

private func runtimeWorkingRoot(from root: URL) -> URL {
  let fm = FileManager.default
  if fm.fileExists(atPath: root.appendingPathComponent("configs").path) {
    return root
  }
  let parent = root.deletingLastPathComponent()
  if fm.fileExists(atPath: parent.appendingPathComponent("configs").path) {
    return parent
  }
  return root
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var statusItem: NSStatusItem?
  private var statusMenuItem: NSMenuItem?
  private var profileMenuItem: NSMenuItem?
  private let controller = DaemonController.shared
  private var menuTimer: Timer?
  private var iconShowsRunning: Bool?

  func applicationWillFinishLaunching(_ notification: Notification) {
    if daemonModeArgumentsFromCommandLine() != nil {
      NSApp.setActivationPolicy(.prohibited)
      return
    }
    controller.applyDockIconVisibility()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let daemonArgs = daemonModeArgumentsFromCommandLine() {
      NSApp.setActivationPolicy(.prohibited)
      DispatchQueue.global(qos: .userInitiated).async {
        let code = runGehennaDaemon(arguments: daemonArgs)
        DispatchQueue.main.async {
          Darwin.exit(code)
        }
      }
      return
    }

    _ = signal(SIGPIPE, SIG_IGN)
    controller.applyDockIconVisibility()
    setupStatusItem()
    controller.startAutoRefresh()
    controller.updateActiveBundleId()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      self.applyWindowBehavior()
    }
    if controller.autoStartDaemon {
      controller.runSeizedDaemon()
    }
    menuTimer?.invalidate()
    menuTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
      DispatchQueue.main.async {
        self?.refreshMenuStatus()
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !controller.closeToTray
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if controller.closeToTray {
      sender.orderOut(nil)
      return false
    }
    return true
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window.isVisible else { return }
    controller.refreshLog()
  }

  private func applyWindowBehavior() {
    guard let window = NSApplication.shared.windows.first else { return }
    window.delegate = self
    window.level = .floating
    if controller.startMinimized {
      window.orderOut(nil)
    }
  }

  private func setupStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: "Gehenna") {
      image.isTemplate = true
      item.button?.image = image
    } else {
      item.button?.title = "G"
    }
    let menu = NSMenu()
    menu.addItem(NSMenuItem(title: "Show Gehenna", action: #selector(showApp), keyEquivalent: ""))
    let statusMenu = NSMenuItem(title: "Status: Unknown", action: nil, keyEquivalent: "")
    statusMenu.isEnabled = false
    let profileItem = NSMenuItem(title: "Profile: Unknown", action: nil, keyEquivalent: "")
    profileItem.isEnabled = false
    menu.addItem(statusMenu)
    menu.addItem(profileItem)
    menu.addItem(NSMenuItem(title: "Start Daemon", action: #selector(startDaemon), keyEquivalent: ""))
    menu.addItem(NSMenuItem(title: "Stop Daemon", action: #selector(stopDaemon), keyEquivalent: ""))
    menu.addItem(NSMenuItem(title: "Reload Configs", action: #selector(reloadConfigs), keyEquivalent: ""))
    menu.addItem(NSMenuItem(title: "Restart Daemon", action: #selector(restartDaemon), keyEquivalent: ""))
    menu.addItem(NSMenuItem.separator())
    menu.addItem(NSMenuItem(title: "Quit Gehenna", action: #selector(quitApp), keyEquivalent: "q"))
    menu.items.forEach { $0.target = self }
    menu.autoenablesItems = false
    item.menu = menu
    statusItem = item
    statusMenuItem = statusMenu
    profileMenuItem = profileItem
    refreshMenuStatus()
  }

  @objc private func showApp() {
    NSApp.activate(ignoringOtherApps: true)
    NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
  }

  @objc private func startDaemon() {
    controller.runSeizedDaemon()
  }

  @objc private func stopDaemon() {
    controller.stopDaemon()
  }

  @objc private func restartDaemon() {
    controller.restartDaemon()
  }

  @objc private func reloadConfigs() {
    controller.reloadConfigs()
  }

  @objc private func quitApp() {
    controller.stopDaemon()
    NSApplication.shared.terminate(nil)
  }

  private func refreshMenuStatus() {
    controller.refreshStatus()
    for item in statusItem?.menu?.items ?? [] {
      switch item.action {
      case #selector(startDaemon): item.isEnabled = !controller.isRunning
      case #selector(stopDaemon), #selector(restartDaemon), #selector(reloadConfigs):
        item.isEnabled = controller.isRunning
      default: break
      }
    }
    let statusText = controller.isRunning ? "Running" : "Stopped"
    let statusTitle = "Status: \(statusText) • Layer \(controller.currentLayer)"
    if statusMenuItem?.title != statusTitle {
      statusMenuItem?.title = statusTitle
    }
    let profileTitle = "Profile: \(controller.profileName ?? "(none)")"
    if profileMenuItem?.title != profileTitle {
      profileMenuItem?.title = profileTitle
    }
    updateStatusIcon(isRunning: controller.isRunning)
  }

  private func updateStatusIcon(isRunning: Bool) {
    guard iconShowsRunning != isRunning else { return }
    iconShowsRunning = isRunning
    let symbolName = isRunning ? "square.grid.3x3.fill" : "square.grid.3x3"
    if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Gehenna") {
      image.isTemplate = true
      statusItem?.button?.image = image
      statusItem?.button?.title = ""
    } else {
      statusItem?.button?.title = "G"
    }
  }
}

@main
struct GehennaApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    WindowGroup {
      if daemonModeArgumentsFromCommandLine() == nil {
        ContentView()
      } else {
        EmptyView()
      }
    }
    .windowResizability(.contentMinSize)
  }
}
