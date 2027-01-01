import AVFoundation
import Foundation
import UIKit

/// AppDelegate 在主线程管理订阅。用独立的 NotificationCenter 即可测试整条
/// 通知链，不需要访问 AVAudioSession.sharedInstance() 或启动播放器。
final class AudioEventObservers {
  private let center: NotificationCenter
  private let bridge: AppleAudioEventBridge
  private var binding: AppleAudioEventMapper?
  private var tokens: [NSObjectProtocol] = []

  init(
    center: NotificationCenter = .default,
    bridge: AppleAudioEventBridge = SystemAppleAudioEventBridge()
  ) {
    self.center = center
    self.bridge = bridge
  }

  deinit { detach() }

  @discardableResult
  func registerOnce() -> Bool {
    guard binding == nil else { return false }
    let mapper = AppleAudioEventMapper(bridge: bridge)
    binding = mapper
    // 单场景应用；两种后台通知即使同时到达，Rust 的暂停也是幂等的。
    // 回前台没有对应的恢复事件，必须由用户手动继续。
    for name in [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification] {
      tokens.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak mapper] _ in
        mapper?.postCurrent(.backgrounded)
      })
    }
    // AVAudioSession 在主线程发布中断通知。只有这一对通知读写捕获的代次。
    tokens.append(center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak mapper] note in
      mapper?.handleInterruptionNotification(note.userInfo)
    })
    tokens.append(center.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
    ) { [weak mapper] note in
      mapper?.handleRouteChangeNotification(note.userInfo)
    })
    tokens.append(center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil
    ) { [weak mapper] _ in
      mapper?.postCurrent(.mediaServicesReset)
    })
    return true
  }

  func detach() {
    binding = nil
    for token in tokens { center.removeObserver(token) }
    tokens.removeAll()
  }
}
