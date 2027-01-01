import AVFoundation
import Foundation
import Testing
import UIKit
@testable import Runner

/// 一次事件投递记录：显式代次 + 事件码。
private struct RecordedPost: Equatable {
  let generation: UInt64
  let event: AppleAudioEventCode
}

/// 合成 S3a C 桥：只镜像头文件契约（代次 0 / 过期返回 IGNORED，当前代次返回 OK），
/// 记录每次调用的显式代次与事件码。不建 Player、不开音频、不跑播放状态机。
private final class FakeEventBridge: AppleAudioEventBridge, @unchecked Sendable {
  private let lock = NSLock()
  private var currentGeneration: UInt64
  private var statusOverride: Int32?
  private var recorded: [RecordedPost] = []

  init(generation: UInt64 = 0) {
    self.currentGeneration = generation
  }

  /// 模拟切歌/新播放请求：只推进代次，不建任何音乐状态。
  func setGeneration(_ value: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    currentGeneration = value
  }

  /// 注入 C 桥返回码（例如 IGNORED/INVALID_ARGUMENT/未知失败）。
  func overrideStatus(_ status: Int32?) {
    lock.lock()
    defer { lock.unlock() }
    statusOverride = status
  }

  var posts: [RecordedPost] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  var postedEvents: [AppleAudioEventCode] { posts.map(\.event) }

  func outputGeneration() -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return currentGeneration
  }

  func postOutputEvent(generation: UInt64, event: AppleAudioEventCode) -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    recorded.append(RecordedPost(generation: generation, event: event))
    if let statusOverride { return statusOverride }
    guard generation != 0 else { return 1 }
    return generation == currentGeneration ? 0 : 1
  }
}

private func interruptionUserInfo(
  _ type: AVAudioSession.InterruptionType,
  options: AVAudioSession.InterruptionOptions = []
) -> [AnyHashable: Any] {
  [
    AVAudioSessionInterruptionTypeKey: NSNumber(value: type.rawValue),
    AVAudioSessionInterruptionOptionKey: NSNumber(value: options.rawValue),
  ]
}

private func routeUserInfo(_ reason: AVAudioSession.RouteChangeReason) -> [AnyHashable: Any] {
  [AVAudioSessionRouteChangeReasonKey: NSNumber(value: reason.rawValue)]
}

/// 仅向测试私有的通知中心注入事件，走生产观察者及解析逻辑。
private final class Pipeline {
  let bridge: FakeEventBridge
  let center = NotificationCenter()
  let observers: AudioEventObservers

  init(generation: UInt64) {
    bridge = FakeEventBridge(generation: generation)
    observers = AudioEventObservers(center: center, bridge: bridge)
    observers.registerOnce()
  }

  func interrupt(_ type: AVAudioSession.InterruptionType,
                 options: AVAudioSession.InterruptionOptions = []) {
    center.post(name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: interruptionUserInfo(type, options: options))
  }

  func route(_ reason: AVAudioSession.RouteChangeReason) {
    center.post(name: AVAudioSession.routeChangeNotification, object: nil,
                userInfo: routeUserInfo(reason))
  }
}

@MainActor
struct AudioEventsTests {
  @Test func registersOnceAndDetachInvalidatesCapture() {
    let p = Pipeline(generation: 4)
    #expect(!p.observers.registerOnce())
    p.center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    p.interrupt(.began)
    p.observers.detach()
    p.observers.detach()
    p.route(.oldDeviceUnavailable)
    #expect(p.observers.registerOnce())
    p.interrupt(.ended, options: .shouldResume)
    p.center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    #expect(p.bridge.postedEvents == [.mediaServicesReset, .interruptionBegan, .mediaServicesReset])
  }

  @Test func backgroundPausesAndForegroundNeverRequestsResume() {
    let p = Pipeline(generation: 7)
    for name in [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification] {
      p.center.post(name: name, object: nil)
      p.center.post(name: UIScene.willEnterForegroundNotification, object: nil)
      p.center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    #expect(p.bridge.posts == Array(repeating: RecordedPost(generation: 7, event: .backgrounded), count: 2))
  }

  @Test func interruptionNeedsOneMatchingBeginAndExplicitPermission() {
    let p = Pipeline(generation: 3)
    p.interrupt(.ended, options: .shouldResume)
    p.interrupt(.began)
    p.interrupt(.began)
    p.interrupt(.ended, options: .shouldResume)
    p.interrupt(.ended, options: .shouldResume)
    p.interrupt(.began)
    p.interrupt(.ended)
    p.interrupt(.began)
    p.center.post(name: AVAudioSession.interruptionNotification, object: nil,
                  userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
    #expect(p.bridge.postedEvents == [
      .interruptionBegan, .interruptionEndedAllowResume,
      .interruptionBegan, .interruptionEndedDenyResume,
      .interruptionBegan, .interruptionEndedDenyResume,
    ])
  }

  @Test func lateEndUsesTheOldGenerationNotTheNewTrack() {
    let bridge = FakeEventBridge(generation: 1)
    let mapper = AppleAudioEventMapper(bridge: bridge)
    mapper.handleInterruptionNotification(interruptionUserInfo(.began))
    bridge.setGeneration(2)
    let end = mapper.handleInterruptionNotification(interruptionUserInfo(.ended, options: .shouldResume))
    #expect(end.generation == 1)
    #expect(end.outcome == .ignored)
    #expect(!end.mergedIntoMailbox)
    #expect(bridge.posts.last == RecordedPost(generation: 1, event: .interruptionEndedAllowResume))
  }

  @Test func ignoredBeginDoesNotArmAnEnd() {
    let p = Pipeline(generation: 1)
    p.bridge.overrideStatus(1)
    p.interrupt(.began)
    p.bridge.overrideStatus(nil)
    p.interrupt(.ended, options: .shouldResume)
    #expect(p.bridge.postedEvents == [.interruptionBegan])
    p.interrupt(.began)
    p.interrupt(.ended)
    #expect(p.bridge.postedEvents == [.interruptionBegan, .interruptionBegan, .interruptionEndedDenyResume])
  }

  @Test func routeLossPausesAndRestorationDoesNotRequestPlayback() {
    let p = Pipeline(generation: 9)
    p.route(.oldDeviceUnavailable)
    p.bridge.setGeneration(10)
    p.route(.newDeviceAvailable)
    for reason in [AVAudioSession.RouteChangeReason.routeConfigurationChange, .categoryChange,
                   .override, .wakeFromSleep] {
      p.route(reason)
    }
    #expect(p.bridge.posts == [
      RecordedPost(generation: 9, event: .routeDisconnected),
      RecordedPost(generation: 10, event: .routeConnected),
    ])
  }

  @Test func routeCanRecoverEvenWhenOnlyCPALReportedLoss() {
    let p = Pipeline(generation: 2)
    p.route(.newDeviceAvailable)
    #expect(p.bridge.postedEvents == [.routeConnected])
  }

  @Test func missingOrUnknownSignalsAndZeroGenerationNeverArmResume() {
    let p = Pipeline(generation: 0)
    p.center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    p.interrupt(.began)
    p.route(.oldDeviceUnavailable)
    p.center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    p.bridge.setGeneration(1)
    p.interrupt(.ended, options: .shouldResume)
    for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
      p.center.post(name: name, object: nil)
      p.center.post(name: name, object: nil, userInfo: [
        AVAudioSessionInterruptionTypeKey: 42, AVAudioSessionRouteChangeReasonKey: 999,
      ])
    }
    #expect(p.bridge.posts.isEmpty)
  }

  @Test func mediaResetReportsDeliveryOnlyAndNeverRetriesOrFakesSuccess() {
    let bridge = FakeEventBridge(generation: 11)
    let mapper = AppleAudioEventMapper(bridge: bridge)
    let cases: [(Int32, AppleAudioEventOutcome)] = [
      (0, .merged), (1, .ignored), (-1, .invalidArgument), (-7, .failed(-7)),
    ]
    for (status, expected) in cases {
      bridge.overrideStatus(status)
      let result = mapper.postCurrent(.mediaServicesReset)
      #expect(result.outcome == expected)
      #expect(result.mergedIntoMailbox == (status == 0))
    }
    #expect(bridge.posts == Array(repeating: RecordedPost(generation: 11, event: .mediaServicesReset),
                                  count: cases.count))
  }
}
