import AVFoundation
import Darwin
import Foundation

/// 与 `core/crates/ncm-ffi/src/minincm_apple_audio.h` 一致的 C ABI 回调类型。
/// 返回 0 表示 AVAudioSession 已配置为 `.playback` 并激活，非 0 表示失败。
typealias AppleAudioSessionActivatorFn = @convention(c) () -> Int32

/// `minincm_apple_audio_register_ios_session_activator` 的返回码，与头文件逐值一致。
enum AppleAudioRegistrationCode {
  static let ok: Int32 = 0
  static let invalidArgument: Int32 = -1
  static let alreadyRegistered: Int32 = -2
  static let unsupported: Int32 = -3
  /// 宿主专用：已加载镜像里找不到 Rust 导出符号。非 0，绝不当作已注册成功。
  static let bridgeUnavailable: Int32 = -4
}

/// 宿主侧对注册结果的显式归类：只有 installed / alreadyRegistered 表示回调可用。
/// 其余情况（含 macOS 的 UNSUPPORTED、空指针、符号缺失）不崩溃、不伪绿；
/// Rust 会在首次建流时拒绝，UI 经既有 S3b 错误通路展示并可重试。
enum AudioSessionRegistrationOutcome: Equatable {
  case installed
  case alreadyRegistered
  case unsupported
  case invalidArgument
  case bridgeUnavailable
  case failed(Int32)

  var callbackUsable: Bool {
    switch self {
    case .installed, .alreadyRegistered:
      return true
    case .unsupported, .invalidArgument, .bridgeUnavailable, .failed:
      return false
    }
  }

  static func from(_ status: Int32) -> AudioSessionRegistrationOutcome {
    switch status {
    case AppleAudioRegistrationCode.ok:
      return .installed
    case AppleAudioRegistrationCode.alreadyRegistered:
      return .alreadyRegistered
    case AppleAudioRegistrationCode.unsupported:
      return .unsupported
    case AppleAudioRegistrationCode.invalidArgument:
      return .invalidArgument
    case AppleAudioRegistrationCode.bridgeUnavailable:
      return .bridgeUnavailable
    default:
      return .failed(status)
    }
  }
}

/// 只读/激活门面：真实实现转交 `AVAudioSession.sharedInstance()`，
/// 测试用假实现验证顺序与失败语义，不触碰系统会话。
protocol AudioSessionFacade {
  func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) throws
  func setActive(_ active: Bool) throws
}

struct SystemAudioSessionFacade: AudioSessionFacade {
  /// 只设 `.playback` + `.default`，不追加 options、不强制路由、不申请后台音频。
  func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) throws {
    try AVAudioSession.sharedInstance().setCategory(category, mode: mode)
  }

  func setActive(_ active: Bool) throws {
    try AVAudioSession.sharedInstance().setActive(active)
  }
}

/// C 回调的返回值：0 成功；两个失败码保持非 0 且区分失败阶段，
/// 由 Rust `IOS_SESSION_ACTIVATOR` 转成拒绝起播的可见错误，不吞错、不假成功。
enum AudioSessionActivationStatus {
  static let ok: Int32 = 0
  static let categoryFailed: Int32 = 1
  static let activationFailed: Int32 = 2
}

/// 会话激活顺序固定为：先 `setCategory(.playback, mode: .default)`，再 `setActive(true)`。
/// 只在 Rust 控制线程首次建流或重建输出前回调时执行，不在宿主启动/探测/空闲时执行。
enum AudioSessionActivation {
  static func activate(using session: AudioSessionFacade) -> Int32 {
    do {
      try session.setCategory(.playback, mode: .default)
    } catch {
      return AudioSessionActivationStatus.categoryFailed
    }
    do {
      try session.setActive(true)
    } catch {
      return AudioSessionActivationStatus.activationFailed
    }
    return AudioSessionActivationStatus.ok
  }
}

/// 交给 Rust 的进程期函数指针本体：无捕获上下文、无全局可变状态、线程安全、
/// 绝不 throw、不呼唤 Flutter/Swift UI、不调用播放器 API。
private func minincmIosAudioSessionActivator() -> Int32 {
  AudioSessionActivation.activate(using: SystemAudioSessionFacade())
}

/// 进程期有效回调；注册后由 Rust `OnceLock` 保存同一函数指针。
let iosAudioSessionActivatorCallback: AppleAudioSessionActivatorFn =
  minincmIosAudioSessionActivator

/// 注册门面：真实实现用 `dlsym(RTLD_DEFAULT)` 查 Rust 导出符号（与 KeychainTests
/// 的宿主符号访问方式一致），测试用假实现记录回调、不污染进程全局 OnceLock。
protocol AppleAudioRegistrationFacade {
  func registerSessionActivator(_ callback: AppleAudioSessionActivatorFn) -> Int32
}

struct SystemAppleAudioRegistration: AppleAudioRegistrationFacade {
  static let symbol = "minincm_apple_audio_register_ios_session_activator"

  private typealias RegisterFn = @convention(c) (AppleAudioSessionActivatorFn?) -> Int32

  func registerSessionActivator(_ callback: AppleAudioSessionActivatorFn) -> Int32 {
    // Darwin RTLD_DEFAULT 是 ((void *) -2)：在全部已加载镜像里查找，
    // Debug 构建的宿主代码可能位于 Runner.debug.dylib。
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)!
    guard let raw = dlsym(rtldDefault, SystemAppleAudioRegistration.symbol) else {
      return AppleAudioRegistrationCode.bridgeUnavailable
    }
    let register = unsafeBitCast(raw, to: RegisterFn.self)
    // Rust 侧首个注册生效并持有该函数指针；重复注册返回 -2 且保留首个回调。
    return register(callback)
  }
}

/// 宿主注册器：每进程只向 Rust 注册一次并缓存首次结果，重复调用不再触碰注册门面；
/// 只登记回调，不调用 setCategory/setActive。线程安全，绝不阻塞播放 API。
final class AudioSessionRegistrar: @unchecked Sendable {
  private let registration: AppleAudioRegistrationFacade
  private let callback: AppleAudioSessionActivatorFn
  private let lock = NSLock()
  private var cachedOutcome: AudioSessionRegistrationOutcome?

  init(
    registration: AppleAudioRegistrationFacade = SystemAppleAudioRegistration(),
    callback: AppleAudioSessionActivatorFn = iosAudioSessionActivatorCallback
  ) {
    self.registration = registration
    self.callback = callback
  }

  /// 首次调用把进程期回调注册进 `minincm_apple_audio_register_ios_session_activator`；
  /// 后续调用（含引擎重建）直接返回缓存结果，不会反复注册或覆盖首个回调。
  @discardableResult
  func registerOnce() -> AudioSessionRegistrationOutcome {
    lock.lock()
    defer { lock.unlock() }
    if let cachedOutcome { return cachedOutcome }
    let status = registration.registerSessionActivator(callback)
    let outcome = AudioSessionRegistrationOutcome.from(status)
    cachedOutcome = outcome
    return outcome
  }
}

/// AppDelegate 引擎初始化阶段使用的进程单例：只注册回调，不激活会话。
enum AudioSessionBootstrap {
  static let registrar = AudioSessionRegistrar()

  @discardableResult
  static func registerOnEngineSetup() -> AudioSessionRegistrationOutcome {
    registrar.registerOnce()
  }
}
