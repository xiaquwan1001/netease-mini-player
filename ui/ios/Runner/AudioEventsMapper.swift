import AVFoundation
import Foundation

/// 中断通知的解析结果（只读 userInfo，不触碰 AVAudioSession 实例）。
enum AudioInterruptionSignal: Equatable {
  case began
  case ended(allowResume: Bool)
  case other
}

/// 路由变化通知的解析结果；只映射设备丢失/重新可用，其余 reason 一律 `.other`。
enum AudioRouteChangeSignal: Equatable {
  case disconnected
  case connected
  case other
}

enum AudioEventParsing {
  /// `AVAudioSessionInterruptionTypeKey` + `AVAudioSessionInterruptionOptionKey`。
  /// 只有 `.ended` 且系统 options 含 `.shouldResume` 才返回 `allowResume: true`。
  static func interruptionSignal(from userInfo: [AnyHashable: Any]?) -> AudioInterruptionSignal {
    guard
      let rawType = (userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
      let type = AVAudioSession.InterruptionType(rawValue: rawType)
    else {
      return .other
    }
    switch type {
    case .began:
      return .began
    case .ended:
      let rawOptions =
        (userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
      let allowResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
        .contains(.shouldResume)
      return .ended(allowResume: allowResume)
    @unknown default:
      return .other
    }
  }

  /// 耳机/蓝牙断开或没有适用的路由都按输出丢失处理，不把类别变化当作拔出。
  static func routeChangeSignal(from userInfo: [AnyHashable: Any]?) -> AudioRouteChangeSignal {
    guard
      let rawReason = (userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue,
      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
    else {
      return .other
    }
    switch reason {
    case .oldDeviceUnavailable, .noSuitableRouteForCategory:
      return .disconnected
    case .newDeviceAvailable:
      return .connected
    default:
      return .other
    }
  }
}

/// 一次通知的投递记录：`event == nil` 表示被本地去重/忽略，没有调用 C 桥。
/// `outcome` 逐值反映 C 桥返回码；`mergedIntoMailbox` 不代表已暂停或已恢复播放。
struct AudioEventDispatch: Equatable {
  let event: AppleAudioEventCode?
  let generation: UInt64
  let outcome: AppleAudioEventOutcome

  static let ignored = AudioEventDispatch(
    event: nil, generation: 0, outcome: .ignored)

  var mergedIntoMailbox: Bool { outcome.mergedIntoMailbox }
}

/// 每次订阅独立持有一次中断的捕获。中断通知在主队列串行配对；路由通知可能
/// 来自后台线程，只访问只读的桥，直接写 Rust 原子邮箱，不等待主队列。
final class AppleAudioEventMapper {
  private let bridge: AppleAudioEventBridge
  private var interruptionGeneration: UInt64?

  init(bridge: AppleAudioEventBridge) {
    self.bridge = bridge
  }

  @discardableResult
  func handleInterruptionNotification(_ userInfo: [AnyHashable: Any]?) -> AudioEventDispatch {
    switch AudioEventParsing.interruptionSignal(from: userInfo) {
    case .began:
      let generation = bridge.outputGeneration()
      guard generation != interruptionGeneration else { return .ignored }
      let result = post(.interruptionBegan, generation: generation)
      // 过期或未投递的开始不能为后来的 ended 授权。
      interruptionGeneration = result.mergedIntoMailbox ? generation : nil
      return result
    case .ended(let allowResume):
      guard let generation = interruptionGeneration else { return .ignored }
      interruptionGeneration = nil
      // 不能重新读当前曲目；是否仍有恢复意图只由 Rust 判断。
      return post(
        allowResume ? .interruptionEndedAllowResume : .interruptionEndedDenyResume,
        generation: generation)
    case .other:
      return .ignored
    }
  }

  @discardableResult
  func handleRouteChangeNotification(_ userInfo: [AnyHashable: Any]?) -> AudioEventDispatch {
    // CPAL 也可先报丢失。不能靠本地布尔值抑制新设备通知，否则 Rust 可能
    // 永远无法清除 route_lost。重复通知在同一个 Rust 邮箱/协调器里合并。
    switch AudioEventParsing.routeChangeSignal(from: userInfo) {
    case .disconnected: return postCurrent(.routeDisconnected)
    case .connected: return postCurrent(.routeConnected)
    case .other: return .ignored
    }
  }

  @discardableResult
  func postCurrent(_ event: AppleAudioEventCode) -> AudioEventDispatch {
    post(event, generation: bridge.outputGeneration())
  }

  private func post(_ event: AppleAudioEventCode, generation: UInt64) -> AudioEventDispatch {
    guard generation != 0 else { return .ignored }
    let status = bridge.postOutputEvent(generation: generation, event: event)
    return AudioEventDispatch(
      event: event, generation: generation, outcome: AppleAudioEventOutcome.from(status))
  }
}
