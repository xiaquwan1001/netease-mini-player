/// C callback configured by the iOS host for AVAudioSession.
/// macOS has no AVAudioSession and refuses every activator before the C bridge.
typealias AudioSessionActivatorCallback = @convention(c) () -> Int32

/// `minincm_apple_audio_post_output_event` 的宿主事件码（见 minincm_apple_audio.h）。
enum AudioOutputEvent: Int32, CaseIterable {
  case backgrounded = 0
  case interruptionBegan = 1
  case interruptionEndedAllowResume = 2
  case interruptionEndedDenyResume = 3
  case routeDisconnected = 4
  case routeConnected = 5
  case mediaServicesReset = 6
  case outputFailed = 7
}

/// S3a C 桥的稳定状态投影；未识别的非零返回值一律映射为 `.failed`，
/// 绝不折叠成 `.ok` 或猜测播放成功。
enum AppleAudioStatus: Equatable {
  case ok
  case ignored
  case invalidArgument
  case alreadyRegistered
  case unsupported
  case failed

  init(rawValue: Int32) {
    switch rawValue {
    case 0: self = .ok
    case 1: self = .ignored
    case -1: self = .invalidArgument
    case -2: self = .alreadyRegistered
    case -3: self = .unsupported
    default: self = .failed
    }
  }

  /// 仅 `.ok` 表示事件已合并进 Rust 邮箱，不代表已开始或恢复播放。
  var isMerged: Bool { self == .ok }
}

/// 可注入的 S3a C 桥门面。只包含明确的三个入口：注册 iOS 会话激活器、
/// 读取已有 Player 的请求代次、按显式代次投递事件；没有建 Player、打开/探测
/// CoreAudio 设备或设备回退的入口。
protocol AppleAudioBridge {
  func registerIOSSessionActivator(_ activator: AudioSessionActivatorCallback?) -> Int32
  func outputGeneration() -> UInt64
  func postOutputEvent(generation: UInt64, event: Int32) -> Int32
}

@_silgen_name("minincm_apple_audio_register_ios_session_activator")
private func minincmAppleAudioRegisterIOSSessionActivator(
  _ activator: AudioSessionActivatorCallback
) -> Int32

@_silgen_name("minincm_apple_audio_output_generation")
private func minincmAppleAudioOutputGeneration() -> UInt64

@_silgen_name("minincm_apple_audio_post_output_event")
private func minincmAppleAudioPostOutputEvent(_ generation: UInt64, _ event: Int32) -> Int32

/// 真实 C 桥实现；符号只由 Apple 版 `ncm_ffi` 静态库导出。
struct MinincmAppleAudioBridge: AppleAudioBridge {
  func registerIOSSessionActivator(_ activator: AudioSessionActivatorCallback?) -> Int32 {
    guard let activator else { return -1 }
    return minincmAppleAudioRegisterIOSSessionActivator(activator)
  }

  func outputGeneration() -> UInt64 {
    minincmAppleAudioOutputGeneration()
  }

  func postOutputEvent(generation: UInt64, event: Int32) -> Int32 {
    minincmAppleAudioPostOutputEvent(generation, event)
  }
}

/// macOS 宿主最小音频设备/输出边界。
///
/// 只包装 S3a 的只读代次查询与带代次系统事件投递：不持有 Player、不创建
/// 音乐状态机、不探测/打开 CoreAudio 设备、不在实时回调做 I/O、不做设备回退。
/// 默认输出仍由 Rust/rodio/CPAL 在首次真实播放时按需建立；启动与探测路径
/// 不注册 iOS AVAudioSession 激活器，也不占用默认输出。
struct AudioDeviceHost {
  private let bridge: AppleAudioBridge

  init(bridge: AppleAudioBridge = MinincmAppleAudioBridge()) {
    self.bridge = bridge
  }

  /// 启动/探测路径可用的唯一查询：读取已有 Player 的请求代次（0 = 尚无播放
  /// 请求或 Player 尚未创建）。不创建 Player、不激活会话、不打开输出。
  func probeGeneration() -> UInt64 {
    bridge.outputGeneration()
  }

  /// macOS 没有 AVAudioSession：拒绝 iOS 会话激活器，并且不调用 C 注册入口。
  /// 空回调按 C ABI 归为 invalidArgument，非空一律 unsupported。
  func registerIOSSessionActivator(
    _ activator: AudioSessionActivatorCallback?
  ) -> AppleAudioStatus {
    activator == nil ? .invalidArgument : .unsupported
  }

  /// 投递携带开始时代次的系统事件。迟到的旧代次、代次 0、无活动请求或
  /// 尚未启动的 Player 由 Rust 忽略；`.ok` 只代表已合并，不代表已恢复播放。
  func post(_ event: AudioOutputEvent, generation: UInt64) -> AppleAudioStatus {
    AppleAudioStatus(
      rawValue: bridge.postOutputEvent(generation: generation, event: event.rawValue)
    )
  }

  /// 默认输出失败必须以发起请求时的代次显式上报给 Rust，不能吞掉或伪造成功。
  /// 代次 0 直接按忽略处理，保留用户再次起播/重试的入口；本类型不删除缓存，
  /// 也不替 Rust/Dart 决定是否重试。
  func reportOutputFailure(generation: UInt64) -> AppleAudioStatus {
    guard generation != 0 else { return .ignored }
    return post(.outputFailed, generation: generation)
  }

  /// 当前有活动请求时读取其代次并上报输出失败；无活动请求返回 ignored。
  func reportCurrentOutputFailure() -> AppleAudioStatus {
    reportOutputFailure(generation: bridge.outputGeneration())
  }
}
