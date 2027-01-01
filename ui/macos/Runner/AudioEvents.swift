import Foundation

/// macOS 宿主可观察到的系统输出/电源事件。
///
/// 只表达系统事实，不含播放语义；映射成 S3a 事件码与显式代次由 `AudioEvents` 决定。
enum AudioSystemEvent: Equatable {
  case defaultOutputChanged
  case willSleep
  case didWake
}

/// 系统通知都交到主队列。只读默认设备 ID，不打开设备或创建输出。
protocol AudioSystemEventSource: AnyObject {
  func defaultOutputID() -> UInt32
  func register(handler: @escaping (AudioSystemEvent) -> Void) -> Bool
  func unregister()
}

/// 一次系统事件被宿主跳过投递的原因。
enum AudioEventSkipReason: Equatable {
  /// 重复事件（同一路由状态、重复睡眠或重复唤醒），不重复打扰 C 桥。
  case duplicate
  /// 没有配对 `willSleep` 的 `didWake`，不伪造系统事实。
  case unpairedWake
  /// 当前没有活动播放请求（代次 0），宿主不投递也不伪造成功。
  case zeroGeneration
}

/// 一次系统事件的处理结果。只有 `.posted(..., status: .ok)` 表示事件已合并进
/// Rust 邮箱，不代表已暂停或已恢复播放；ignored/失败/跳过一律不算成功。
enum AudioEventDelivery: Equatable {
  case posted(event: AudioOutputEvent, generation: UInt64, status: AppleAudioStatus)
  case skipped(reason: AudioEventSkipReason)

  var isMerged: Bool {
    if case .posted(_, _, let status) = self {
      return status.isMerged
    }
    return false
  }
}

/// macOS 宿主系统事件观察者与 S3a 事件投递器。
///
/// 只做两件事：每引擎/窗口注册一次系统观察者（`start`/`stop` 均幂等），以及
/// 在系统事件到达时按显式代次把事件投递到 Rust。
/// 不创建 Player、不打开或探测 CoreAudio 输出、不强制切换输出设备、不做设备
/// fallback、不自动恢复播放，也不持有第二套音乐状态机。所有状态只在 main 队列读写。
final class AudioEvents {
  private final class Binding {}
  private let host: AudioDeviceHost
  private let source: AudioSystemEventSource
  private var binding: Binding?
  private var outputID: UInt32 = 0
  /// `willSleep` 时捕获的请求代次，供成对的 `didWake` 复用；nil 表示未在睡眠内。
  private var sleepGeneration: UInt64?
  private(set) var lastDelivery: AudioEventDelivery?

  init(
    host: AudioDeviceHost = AudioDeviceHost(),
    source: AudioSystemEventSource = CoreAudioSystemEventSource()
  ) {
    self.host = host
    self.source = source
  }

  deinit { stop() }

  /// 记录设备 ID 基线，不投递事件；过期的监听块在重绑之后也不能再生效。
  @discardableResult
  func start() -> Bool {
    guard binding == nil else { return true }
    let current = Binding()
    guard source.register(handler: { [weak self, weak current] event in
      guard let self, let current, self.binding === current else { return }
      self.handle(event)
    }) else { return false }
    binding = current
    outputID = source.defaultOutputID()
    return true
  }

  func stop() {
    guard binding != nil else { return }
    binding = nil
    sleepGeneration = nil
    source.unregister()
  }

  private func handle(_ event: AudioSystemEvent) {
    switch event {
    case .defaultOutputChanged:
      let generation = host.probeGeneration()
      updateRoute(generation: generation, device: source.defaultOutputID())
    case .willSleep:
      guard sleepGeneration == nil else {
        lastDelivery = .skipped(reason: .duplicate)
        return
      }
      let generation = host.probeGeneration()
      sleepGeneration = generation
      deliver(.backgrounded, generation: generation)
    case .didWake:
      guard let generation = sleepGeneration else {
        lastDelivery = .skipped(reason: .unpairedWake)
        return
      }
      sleepGeneration = nil
      // 睡眠期间设备可能改变。唤醒不等于接回耳机；不查询新曲的代次。
      // 同一输出仍在时，通知 Rust 丢弃睡眠前的流。后台暂停撤销了恢复意图，
      // 重开须等用户手动继续，绝不发送 interruptionEndedAllowResume。
      let device = source.defaultOutputID()
      if device != outputID {
        updateRoute(generation: generation, device: device)
      } else {
        deliver(device == 0 ? .routeDisconnected : .mediaServicesReset, generation: generation)
      }
    }
  }

  private func updateRoute(generation: UInt64, device next: UInt32) {
    guard next != outputID else {
      lastDelivery = .skipped(reason: .duplicate)
      return
    }
    // CoreAudio 可以只通知一次 A → B（包括拔掉耳机后系统选中扬声器）。
    // 先撤销旧输出，再按同一代次报告新设备，只允许用户手动继续。
    if generation == 0 {
      outputID = next
      lastDelivery = .skipped(reason: .zeroGeneration)
      return
    }
    // 只在邮箱接受后推进基线；失败时不能跳过暂停而只报接通。
    if outputID != 0 {
      guard deliver(.routeDisconnected, generation: generation) else { return }
      outputID = 0
    }
    if next != 0 && deliver(.routeConnected, generation: generation) {
      outputID = next
    }
  }

  /// 代次 0 不打扰 C 桥；其余按显式代次投递并如实记录返回状态。
  @discardableResult
  private func deliver(_ event: AudioOutputEvent, generation: UInt64) -> Bool {
    guard generation != 0 else {
      lastDelivery = .skipped(reason: .zeroGeneration)
      return false
    }
    let status = host.post(event, generation: generation)
    lastDelivery = .posted(event: event, generation: generation, status: status)
    return status.isMerged
  }
}
