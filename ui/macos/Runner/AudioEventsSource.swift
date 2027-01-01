import AppKit
import CoreAudio

/// 仅订阅系统对象的默认输出属性，不创建 IOProc、不启动音频设备。
final class CoreAudioSystemEventSource: AudioSystemEventSource {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private let center: NotificationCenter
  private var listener: AudioObjectPropertyListenerBlock?
  private var tokens: [NSObjectProtocol] = []

  init() {
    center = NSWorkspace.shared.notificationCenter
  }

  private var address: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }

  /// 在主队列读取默认 ID。无设备或无法确认路由时，保守按不可用处理。
  func defaultOutputID() -> UInt32 {
    var property = address
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device)
    return status == noErr ? device : 0
  }

  func register(handler: @escaping (AudioSystemEvent) -> Void) -> Bool {
    guard listener == nil else { return true }
    // 默认输出属性变化由 HAL 异步分发到指定队列，不在实时音频线程读属性。
    let block: AudioObjectPropertyListenerBlock = { _, _ in handler(.defaultOutputChanged) }
    var property = address
    guard AudioObjectAddPropertyListenerBlock(system, &property, .main, block) == noErr else {
      return false
    }
    listener = block
    tokens = [
      center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
        handler(.willSleep)
      },
      center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
        handler(.didWake)
      },
    ]
    return true
  }

  func unregister() {
    guard let block = listener else { return }
    listener = nil
    var property = address
    AudioObjectRemovePropertyListenerBlock(system, &property, .main, block)
    for token in tokens { center.removeObserver(token) }
    tokens.removeAll()
  }
}
