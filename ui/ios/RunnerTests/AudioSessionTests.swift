import AVFoundation
import Dispatch
import Foundation
import Testing
@testable import Runner

/// 合成 AVAudioSession 门面：记录调用顺序、可注入失败，不触碰真实 AVAudioSession。
private final class FakeAudioSession: AudioSessionFacade, @unchecked Sendable {
  enum Event: Equatable {
    case setCategory(category: String, mode: String)
    case setActive(Bool)
  }

  private let lock = NSLock()
  private var recorded: [Event] = []
  private var categoryFailure = false
  private var activationFailure = false

  func configureFailure(category: Bool, activation: Bool) {
    lock.lock()
    defer { lock.unlock() }
    categoryFailure = category
    activationFailure = activation
  }

  func reset() {
    lock.lock()
    defer { lock.unlock() }
    recorded.removeAll()
    categoryFailure = false
    activationFailure = false
  }

  var events: [Event] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  func setCategory(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) throws {
    lock.lock()
    recorded.append(.setCategory(category: category.rawValue, mode: mode.rawValue))
    let shouldFail = categoryFailure
    lock.unlock()
    if shouldFail {
      throw NSError(domain: "AudioSessionTests", code: 11)
    }
  }

  func setActive(_ active: Bool) throws {
    lock.lock()
    recorded.append(.setActive(active))
    let shouldFail = activationFailure
    lock.unlock()
    if shouldFail {
      throw NSError(domain: "AudioSessionTests", code: 12)
    }
  }
}

/// 合成注册门面：记录收到的回调并按注入状态返回，不触碰 Rust OnceLock。
private final class FakeRegistration: AppleAudioRegistrationFacade, @unchecked Sendable {
  private let lock = NSLock()
  private var storedCallbacks: [AppleAudioSessionActivatorFn] = []
  private let status: Int32

  init(status: Int32 = AppleAudioRegistrationCode.ok) {
    self.status = status
  }

  var callbacks: [AppleAudioSessionActivatorFn] {
    lock.lock()
    defer { lock.unlock() }
    return storedCallbacks
  }

  var registerCount: Int { callbacks.count }

  func registerSessionActivator(_ callback: AppleAudioSessionActivatorFn) -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    storedCallbacks.append(callback)
    return status
  }
}

/// 合成 Rust OnceLock 语义：首个回调保留，后续注册返回 ALREADY_REGISTERED。
private final class FakeOnceRegistration: AppleAudioRegistrationFacade, @unchecked Sendable {
  private let lock = NSLock()
  private var storedCallback: AppleAudioSessionActivatorFn?
  private var callCount = 0
  private var acceptedCount = 0

  var registerCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return callCount
  }

  var installedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return acceptedCount
  }

  var hasInstalledCallback: Bool {
    lock.lock()
    defer { lock.unlock() }
    return storedCallback != nil
  }

  func registerSessionActivator(_ callback: AppleAudioSessionActivatorFn) -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    callCount += 1
    guard storedCallback == nil else {
      return AppleAudioRegistrationCode.alreadyRegistered
    }
    storedCallback = callback
    acceptedCount += 1
    return AppleAudioRegistrationCode.ok
  }
}

/// 并发用例收集结果用的小盒子。
private final class ResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [Value] = []

  func append(_ value: Value) {
    lock.lock()
    defer { lock.unlock() }
    storage.append(value)
  }

  var values: [Value] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

/// 合成 Rust 侧建流门控契约：打开输出前调用激活回调；非 0 拒绝起播且不动缓存。
private final class FakePlaybackGate {
  private(set) var outputOpen = false
  private(set) var attempts = 0
  private(set) var lastFailure: Int32?
  private(set) var cachedTrackCount = 1

  func requestPlay(activate: AppleAudioSessionActivatorFn) -> Int32 {
    attempts += 1
    let status = activate()
    if status == AudioSessionActivationStatus.ok {
      lastFailure = nil
      outputOpen = true
    } else {
      lastFailure = status
      outputOpen = false
    }
    return status
  }
}

private let playbackCategoryEvent = FakeAudioSession.Event.setCategory(
  category: AVAudioSession.Category.playback.rawValue,
  mode: AVAudioSession.Mode.default.rawValue
)
private let activePlaybackEvent = FakeAudioSession.Event.setActive(true)

/// 仅 setup 时机用例使用的合成会话：`@convention(c)` 回调不能捕获上下文，
/// 其余用例都用局部假门面，避免并行执行互相干扰。
private let callbackFakeSession = FakeAudioSession()
private func fakeAudioSessionActivatorImpl() -> Int32 {
  AudioSessionActivation.activate(using: callbackFakeSession)
}
private let fakeAudioSessionActivator: AppleAudioSessionActivatorFn =
  fakeAudioSessionActivatorImpl

/// 仅失败/重试用例使用的合成会话与回调，与上面的 setup 用例互不共享全局状态。
private let gateFakeSession = FakeAudioSession()
private func gateAudioSessionActivatorImpl() -> Int32 {
  AudioSessionActivation.activate(using: gateFakeSession)
}
private let gateAudioSessionActivator: AppleAudioSessionActivatorFn =
  gateAudioSessionActivatorImpl

struct AudioSessionTests {
  /// 宿主 setup 只注册回调、不立即激活；重复 setup 不再注册；只有开口回调才配置会话。
  @Test func hostSetupRegistersCallbackOnceAndDoesNotActivateSession() throws {
    callbackFakeSession.reset()
    let registration = FakeRegistration()
    let registrar = AudioSessionRegistrar(
      registration: registration,
      callback: fakeAudioSessionActivator)

    let firstOutcome = registrar.registerOnce()
    #expect(firstOutcome == .installed)
    #expect(registration.registerCount == 1)
    #expect(registration.callbacks.count == 1)
    #expect(
      callbackFakeSession.events.isEmpty,
      "宿主 setup 只能注册回调，不能 setCategory/setActive")

    // 引擎重建/重复 setup：不再次注册、不覆盖首个回调，也不触发激活。
    #expect(registrar.registerOnce() == .installed)
    #expect(registration.registerCount == 1)
    #expect(callbackFakeSession.events.isEmpty)

    // 模拟 Rust 首次建流时调用已注册回调：先 .playback/.default 分类，再激活。
    let storedCallback = try #require(registration.callbacks.first)
    #expect(storedCallback() == AudioSessionActivationStatus.ok)
    #expect(callbackFakeSession.events == [playbackCategoryEvent, activePlaybackEvent])

    // 同一进程期函数指针可被控制线程并发调用：不崩溃、不丢状态、每次返回成功。
    callbackFakeSession.reset()
    let concurrentStatuses = ResultBox<Int32>()
    DispatchQueue.concurrentPerform(iterations: 16) { _ in
      concurrentStatuses.append(storedCallback())
    }
    #expect(
      concurrentStatuses.values
        == Array(repeating: AudioSessionActivationStatus.ok, count: 16))
    #expect(callbackFakeSession.events.count == 32)
  }

  /// 分类失败不继续激活、激活失败保留分类步骤；两种失败都返回非 0 且不伪成功。
  @Test func activationOrdersCategoryThenActiveAndReturnsNonzeroOnFailure() {
    let session = FakeAudioSession()

    session.configureFailure(category: true, activation: false)
    let categoryFailure = AudioSessionActivation.activate(using: session)
    #expect(categoryFailure == AudioSessionActivationStatus.categoryFailed)
    #expect(categoryFailure != 0)
    #expect(session.events == [playbackCategoryEvent], "分类失败时不能继续激活")

    session.reset()
    session.configureFailure(category: false, activation: true)
    let activationFailure = AudioSessionActivation.activate(using: session)
    #expect(activationFailure == AudioSessionActivationStatus.activationFailed)
    #expect(activationFailure != 0)
    #expect(activationFailure != categoryFailure)
    #expect(session.events == [playbackCategoryEvent, activePlaybackEvent])

    session.reset()
    #expect(AudioSessionActivation.activate(using: session) == AudioSessionActivationStatus.ok)
    #expect(session.events == [playbackCategoryEvent, activePlaybackEvent])
  }

  /// OK/ALREADY_REGISTERED 表示回调可用；UNSUPPORTED/INVALID_ARGUMENT/缺失符号都不能伪绿。
  @Test func registrationOutcomesHandleEveryCodeWithoutFakeSuccess() {
    let cases: [(Int32, AudioSessionRegistrationOutcome, Bool)] = [
      (AppleAudioRegistrationCode.ok, .installed, true),
      (AppleAudioRegistrationCode.alreadyRegistered, .alreadyRegistered, true),
      (AppleAudioRegistrationCode.unsupported, .unsupported, false),
      (AppleAudioRegistrationCode.invalidArgument, .invalidArgument, false),
      (AppleAudioRegistrationCode.bridgeUnavailable, .bridgeUnavailable, false),
      (42, .failed(42), false),
    ]
    for (status, expected, usable) in cases {
      let registration = FakeRegistration(status: status)
      let registrar = AudioSessionRegistrar(registration: registration)
      let outcome = registrar.registerOnce()
      #expect(outcome == expected)
      #expect(outcome.callbackUsable == usable)
      #expect(registration.registerCount == 1)
    }
  }

  /// 重复注册返回 ALREADY_REGISTERED 且保留首个回调，不覆盖、不崩溃。
  @Test func duplicateRegistrationKeepsFirstCallbackAndReportsAlreadyRegistered() {
    let registration = FakeOnceRegistration()
    let first = AudioSessionRegistrar(registration: registration)
    let second = AudioSessionRegistrar(registration: registration)

    #expect(first.registerOnce() == .installed)
    #expect(second.registerOnce() == .alreadyRegistered)
    #expect(registration.registerCount == 2)
    #expect(registration.installedCount == 1)
    #expect(registration.hasInstalledCallback)
  }

  /// 并发 setup 与并发激活调用幂等：只注册一次，每次调用都返回 0 且成对配置/激活。
  @Test func concurrentSetupAndActivationAreThreadSafeAndIdempotent() {
    let session = FakeAudioSession()
    let registration = FakeRegistration()
    let registrar = AudioSessionRegistrar(registration: registration)
    let outcomes = ResultBox<AudioSessionRegistrationOutcome>()
    let statuses = ResultBox<Int32>()
    let iterations = 32

    DispatchQueue.concurrentPerform(iterations: iterations) { _ in
      outcomes.append(registrar.registerOnce())
      statuses.append(AudioSessionActivation.activate(using: session))
    }

    #expect(registration.registerCount == 1, "并发 setup 也只能注册一次")
    #expect(outcomes.values.count == iterations)
    #expect(outcomes.values.allSatisfy { $0 == .installed })
    #expect(
      statuses.values == Array(repeating: AudioSessionActivationStatus.ok, count: iterations))

    var categoryEvents = 0
    var activeEvents = 0
    for event in session.events {
      switch event {
      case .setCategory:
        categoryEvents += 1
      case .setActive(true):
        activeEvents += 1
      case .setActive(false):
        Issue.record("激活回调不能关闭会话")
      }
    }
    #expect(categoryEvents == iterations)
    #expect(activeEvents == iterations)
  }

  /// 激活失败时 Rust 侧拒绝起播、错误可见可重试、缓存不删除；重试成功后正常开口。
  @Test func failedActivationRejectsPlaybackAndRetrySucceedsWithoutDroppingCache() throws {
    let session = gateFakeSession
    session.reset()
    let registration = FakeRegistration()
    let registrar = AudioSessionRegistrar(
      registration: registration,
      callback: gateAudioSessionActivator)
    #expect(registrar.registerOnce() == .installed)
    let registeredCallback = try #require(registration.callbacks.first)
    let gate = FakePlaybackGate()

    session.configureFailure(category: false, activation: true)
    let rejected = gate.requestPlay(activate: registeredCallback)
    #expect(rejected == AudioSessionActivationStatus.activationFailed)
    #expect(!gate.outputOpen, "激活失败必须拒绝起播，不能假播放")
    #expect(gate.lastFailure == AudioSessionActivationStatus.activationFailed)
    #expect(gate.cachedTrackCount == 1, "失败不能删除或重下缓存")

    session.configureFailure(category: false, activation: false)
    let retried = gate.requestPlay(activate: registeredCallback)
    #expect(retried == AudioSessionActivationStatus.ok)
    #expect(gate.outputOpen)
    #expect(gate.attempts == 2)
    #expect(gate.cachedTrackCount == 1)
    #expect(session.events == [
      playbackCategoryEvent, activePlaybackEvent,
      playbackCategoryEvent, activePlaybackEvent,
    ])
  }
}
