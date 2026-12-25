import AppKit

final class KeyRepeater {
  private let delay: () -> TimeInterval
  private let interval: () -> TimeInterval
  private var timer: CFRunLoopTimer?
  private var inputId: String?

  init(
    delay: @escaping () -> TimeInterval = { NSEvent.keyRepeatDelay },
    interval: @escaping () -> TimeInterval = { NSEvent.keyRepeatInterval }
  ) {
    self.delay = delay
    self.interval = interval
  }

  func start(inputId: String, repeatKey: @escaping () -> Void) {
    stop()
    self.inputId = inputId
    timer = CFRunLoopTimerCreateWithHandler(
      kCFAllocatorDefault,
      CFAbsoluteTimeGetCurrent() + delay(),
      max(interval(), 0.015),
      0,
      0
    ) { _ in
      repeatKey()
    }
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
  }

  func stop(inputId: String) {
    if self.inputId == inputId {
      stop()
    }
  }

  func stop() {
    if let timer {
      CFRunLoopTimerInvalidate(timer)
    }
    timer = nil
    inputId = nil
  }

  deinit {
    stop()
  }
}
