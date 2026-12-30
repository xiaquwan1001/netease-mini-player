import Foundation
import Testing
@testable import MiniNCM

/// 合成 C 桥：不创建 Player、不打开音频、不触碰 CoreAudio 或真实账号。
private final class FakeAppleAudioBridge: AppleAudioBridge {
  private(set) var registerCalls: [AudioSessionActivatorCallback?] = []
  private(set) var generationCalls = 0
  private(set) var posted: [(generation: UInt64, event: Int32)] = []
  var activeGeneration: UInt64 = 0
  var postHandler: ((UInt64, Int32) -> Int32)?

  func registerIOSSessionActivator(_ activator: AudioSessionActivatorCallback?) -> Int32 {
    registerCalls.append(activator)
    return 0
  }

  func outputGeneration() -> UInt64 {
    generationCalls += 1
    return activeGeneration
  }

  func postOutputEvent(generation: UInt64, event: Int32) -> Int32 {
    posted.append((generation: generation, event: event))
    if let postHandler {
      return postHandler(generation, event)
    }
    guard event >= 0, event <= 7 else { return -1 }
    guard generation != 0, generation == activeGeneration else { return 1 }
    return 0
  }
}

struct AudioDeviceTests {
  @Test func statusesAndEventCodesMatchCHeader() {
    #expect(AudioOutputEvent.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5, 6, 7])
    let cases: [(Int32, AppleAudioStatus)] = [
      (0, .ok),
      (1, .ignored),
      (-1, .invalidArgument),
      (-2, .alreadyRegistered),
      (-3, .unsupported),
      (77, .failed),
    ]
    for (raw, expected) in cases {
      #expect(AppleAudioStatus(rawValue: raw) == expected)
    }
    #expect(AppleAudioStatus.ok.isMerged)
    for status in [
      AppleAudioStatus.ignored, .invalidArgument, .alreadyRegistered, .unsupported, .failed,
    ] {
      #expect(!status.isMerged, "非 ok 状态不能被当作已合并或播放成功")
    }
  }

  @Test func startupAndProbeNeverActivateOrOpenOutput() {
    let bridge = FakeAppleAudioBridge()
    let host = AudioDeviceHost(bridge: bridge)

    // 构造宿主本身不碰桥，不注册会话、不查询、不打开任何输出。
    #expect(bridge.registerCalls.isEmpty)
    #expect(bridge.generationCalls == 0)
    #expect(bridge.posted.isEmpty)

    #expect(host.probeGeneration() == 0)
    #expect(bridge.generationCalls == 1)
    #expect(bridge.registerCalls.isEmpty)
    #expect(bridge.posted.isEmpty)

    bridge.activeGeneration = 9
    #expect(host.probeGeneration() == 9)
    #expect(bridge.generationCalls == 2)
    #expect(bridge.registerCalls.isEmpty)
    #expect(bridge.posted.isEmpty, "探测路径不打开/占用音频输出")
  }

  @Test func macOSRejectsIOSSessionActivatorWithoutCallingBridge() {
    let bridge = FakeAppleAudioBridge()
    let host = AudioDeviceHost(bridge: bridge)
    let activator: AudioSessionActivatorCallback = { 0 }

    #expect(host.registerIOSSessionActivator(activator) == .unsupported)
    #expect(host.registerIOSSessionActivator(nil) == .invalidArgument)
    #expect(bridge.registerCalls.isEmpty, "macOS 绝不调用 iOS 会话激活器注册")
    #expect(bridge.generationCalls == 0)
    #expect(bridge.posted.isEmpty)
  }

  @Test func generationScopedEventsIgnoreZeroStaleAndUnknown() {
    let bridge = FakeAppleAudioBridge()
    let host = AudioDeviceHost(bridge: bridge)

    #expect(host.probeGeneration() == 0)
    #expect(host.post(.outputFailed, generation: 0) == .ignored)
    #expect(host.reportOutputFailure(generation: 0) == .ignored)
    #expect(bridge.posted.map { $0.generation } == [0], "代次 0 的失败上报不再打扰桥")
    #expect(bridge.registerCalls.isEmpty)

    bridge.activeGeneration = 3
    let captured = host.probeGeneration()
    #expect(captured == 3)
    #expect(host.post(.interruptionBegan, generation: captured) == .ok)
    #expect(host.reportCurrentOutputFailure() == .ok)

    // 新播放请求推进代次后，旧代次事件（含中断结束）不得污染新请求。
    bridge.activeGeneration = 4
    #expect(host.post(.interruptionEndedAllowResume, generation: captured) == .ignored)
    #expect(host.reportOutputFailure(generation: captured) == .ignored)
    #expect(host.post(.routeConnected, generation: 4) == .ok)
    #expect(bridge.posted.map { $0.event } == [7, 1, 7, 2, 7, 5])
    #expect(bridge.posted.map { $0.generation } == [0, 3, 3, 3, 3, 4])

    // C 桥的未知事件码/状态在宿主侧有稳定映射，不会假装成功。
    bridge.postHandler = { _, _ in -1 }
    #expect(host.post(.mediaServicesReset, generation: 4) == .invalidArgument)
    bridge.postHandler = { _, _ in 99 }
    #expect(host.post(.mediaServicesReset, generation: 4) == .failed)
  }

  @Test func outputFailureIsVisibleAndRetryableWithoutFakePlaybackOrCacheDeletion() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "minincm-audio-device-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cacheFile = directory.appendingPathComponent("track.part")
    let cacheBytes = Data("synthetic-audio-cache".utf8)
    try cacheBytes.write(to: cacheFile)

    let bridge = FakeAppleAudioBridge()
    let host = AudioDeviceHost(bridge: bridge)

    // 首次起播：请求代次 1 的默认输出失败必须映射成稳定可见失败，不能当播放成功。
    bridge.activeGeneration = 1
    var attempts: [UInt64] = []
    attempts.append(host.probeGeneration())
    bridge.postHandler = { generation, event in
      if generation == 1 && event == AudioOutputEvent.outputFailed.rawValue {
        return 99
      }
      guard event >= 0, event <= 7 else { return -1 }
      return generation == 1 ? 0 : 1
    }
    let failure = host.reportOutputFailure(generation: 1)
    #expect(failure == .failed)
    #expect(!failure.isMerged, "输出失败拒绝起播/不伪造成功")
    #expect(bridge.posted.last?.event == AudioOutputEvent.outputFailed.rawValue)
    #expect(FileManager.default.fileExists(atPath: cacheFile.path))
    let afterFailure = try Data(contentsOf: cacheFile)
    #expect(afterFailure == cacheBytes)

    // 重试：新请求推进代次 2 后宿主仍保留投递入口，不被上一次失败锁死。
    bridge.activeGeneration = 2
    bridge.postHandler = nil
    attempts.append(host.probeGeneration())
    #expect(host.reportOutputFailure(generation: 2) == .ok)
    #expect(attempts == [1, 2])

    // 迟到的旧代次失败不污染新请求；宿主没有自己的播放状态机。
    #expect(host.post(.outputFailed, generation: 1) == .ignored)
    #expect(host.post(.routeConnected, generation: 2) == .ok)
    #expect(bridge.posted.last?.generation == 2)
    #expect(FileManager.default.fileExists(atPath: cacheFile.path), "输出失败与重试不删除缓存")
    let afterRetry = try Data(contentsOf: cacheFile)
    #expect(afterRetry == cacheBytes)
  }
}
