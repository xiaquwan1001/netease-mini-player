import Foundation

/// `minincm_apple_audio_post_output_event` 的宿主事件码，与
/// `core/crates/ncm-ffi/src/minincm_apple_audio.h` 逐值一致。
enum AppleAudioEventCode: Int32, Equatable {
  case backgrounded = 0
  case interruptionBegan = 1
  case interruptionEndedAllowResume = 2
  case interruptionEndedDenyResume = 3
  case routeDisconnected = 4
  case routeConnected = 5
  case mediaServicesReset = 6
  case outputFailed = 7
}

/// C 桥返回码的宿主归类。只有 `.merged` 代表事件已合并进 Rust 播放邮箱，
/// **不代表**已暂停或已恢复播放；`.ignored` 覆盖代次 0/过期/无活动请求/
/// Player 未启动，绝不折叠成成功。
enum AppleAudioEventOutcome: Equatable {
  case merged
  case ignored
  case invalidArgument
  case failed(Int32)

  /// 仅 `.merged` 表示事件真正交给了已有 Player 的邮箱。
  var mergedIntoMailbox: Bool { self == .merged }

  static func from(_ status: Int32) -> AppleAudioEventOutcome {
    switch status {
    case 0:
      return .merged
    case 1:
      return .ignored
    case -1:
      return .invalidArgument
    default:
      return .failed(status)
    }
  }
}

/// 可注入的 S3a 事件桥门面：只有只读代次查询与按显式代次投递事件两个入口。
/// 没有建 Player、开/重建输出、切路由或自动恢复的入口。
protocol AppleAudioEventBridge {
  func outputGeneration() -> UInt64
  func postOutputEvent(generation: UInt64, event: AppleAudioEventCode) -> Int32
}

/// 直链 Rust 静态库导出符号（与 C5 `AudioSessionActivator.swift` 同口径）：
/// 编译/链接期即校验符号存在，避免 Release 裁剪后运行时静默失效。
@_silgen_name("minincm_apple_audio_output_generation")
private func minincmAppleAudioOutputGeneration() -> UInt64

@_silgen_name("minincm_apple_audio_post_output_event")
private func minincmAppleAudioPostOutputEvent(_ generation: UInt64, _ event: Int32) -> Int32

/// 真实 C 桥实现。两个入口都只读已有 Player 的原子状态/邮箱，不初始化播放器、
/// 不打开音频、不等待回执，可在通知回调线程直接调用。
struct SystemAppleAudioEventBridge: AppleAudioEventBridge {
  func outputGeneration() -> UInt64 {
    minincmAppleAudioOutputGeneration()
  }

  func postOutputEvent(generation: UInt64, event: AppleAudioEventCode) -> Int32 {
    minincmAppleAudioPostOutputEvent(generation, event.rawValue)
  }
}
