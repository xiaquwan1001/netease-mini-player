import Testing
@testable import MiniNCM

private final class EventSource: AudioSystemEventSource {
  var output: UInt32 = 10
  var canRegister = true
  var registered = 0
  var removed = 0
  var handler: ((AudioSystemEvent) -> Void)?

  func defaultOutputID() -> UInt32 { output }

  func register(handler: @escaping (AudioSystemEvent) -> Void) -> Bool {
    guard canRegister else { return false }
    registered += 1
    self.handler = handler
    return true
  }

  func unregister() {
    removed += 1
    handler = nil
  }

  func change(to id: UInt32) {
    output = id
    handler?(.defaultOutputChanged)
  }
}

private final class EventBridge: AppleAudioBridge {
  var generation: UInt64 = 1
  var statusOverride: Int32?
  var probes = 0
  var events: [AudioOutputEvent] = []
  var generations: [UInt64] = []

  func registerIOSSessionActivator(_ activator: AudioSessionActivatorCallback?) -> Int32 {
    Issue.record("macOS must not register an iOS audio session")
    return -3
  }

  func outputGeneration() -> UInt64 {
    probes += 1
    return generation
  }

  func postOutputEvent(generation: UInt64, event: Int32) -> Int32 {
    guard let code = AudioOutputEvent(rawValue: event) else { return -1 }
    events.append(code)
    generations.append(generation)
    return statusOverride ?? (generation != 0 && generation == self.generation ? 0 : 1)
  }
}

/// 仅使用合成设备 ID、合成通知和 S3a 假桥；不访问 CoreAudio 设备。
@MainActor
struct AudioEventsTests {
  private let source = EventSource()
  private let bridge = EventBridge()

  private func makeEvents() -> AudioEvents {
    AudioEvents(host: AudioDeviceHost(bridge: bridge), source: source)
  }

  @Test func startIsIdempotentAndStaleListenersCannotReachNewBinding() {
    let events = makeEvents()
    source.canRegister = false
    #expect(!events.start())
    source.canRegister = true
    #expect(events.start())
    #expect(events.start())
    #expect(source.registered == 1)
    #expect(bridge.probes == 0)
    let old = source.handler
    events.stop()
    events.stop()
    #expect(source.removed == 1)
    old?(.willSleep)
    #expect(events.start())
    old?(.willSleep)
    #expect(bridge.events.isEmpty)
    source.handler?(.willSleep)
    #expect(bridge.events == [.backgrounded])
  }

  @Test func releasingWindowOwnerRemovesListeners() {
    var events: AudioEvents? = makeEvents()
    events?.start()
    #expect(source.registered == 1)
    events = nil
    #expect(source.removed == 1)
    #expect(source.handler == nil)
  }

  @Test func lostAndRestoredRouteNeverRequestsResume() {
    let events = makeEvents()
    events.start()
    source.change(to: 0)
    source.change(to: 0)
    #expect(events.lastDelivery == .skipped(reason: .duplicate))
    source.change(to: 20)
    source.change(to: 20)
    #expect(bridge.events == [.routeDisconnected, .routeConnected])
    #expect(bridge.generations == [1, 1])
  }

  @Test func directSwitchAlwaysDropsOldOutputBeforeReportingNewOne() {
    let events = makeEvents()
    events.start()
    source.change(to: 11)
    bridge.generation = 2
    source.change(to: 12)
    #expect(bridge.events == [.routeDisconnected, .routeConnected, .routeDisconnected, .routeConnected])
    #expect(bridge.generations == [1, 1, 2, 2])
    #expect(bridge.probes == 2)
    #expect(events.lastDelivery?.isMerged == true)
  }

  @Test func sleepPausesAndWakeOnlyInvalidatesThePausedStream() {
    let events = makeEvents()
    events.start()
    source.handler?(.didWake)
    #expect(events.lastDelivery == .skipped(reason: .unpairedWake))
    source.handler?(.willSleep)
    source.handler?(.willSleep)
    source.handler?(.didWake)
    source.handler?(.didWake)
    #expect(bridge.events == [.backgrounded, .mediaServicesReset])
    #expect(bridge.probes == 1)
    #expect(bridge.generations == [1, 1])
  }

  @Test func wakingWithoutAnOutputCannotReportConnected() {
    let events = makeEvents()
    events.start()
    source.handler?(.willSleep)
    source.output = 0
    source.handler?(.didWake)
    source.change(to: 0)
    #expect(bridge.events == [.backgrounded, .routeDisconnected])
    source.change(to: 22)
    #expect(bridge.events.last == .routeConnected)
    #expect(events.lastDelivery?.isMerged == true)
  }

  @Test func staleWakeUsesSleepGenerationEvenAfterTrackChanged() {
    let events = makeEvents()
    events.start()
    source.handler?(.willSleep)
    bridge.generation = 2
    source.handler?(.didWake)
    #expect(bridge.generations == [1, 1])
    #expect(bridge.probes == 1)
    #expect(events.lastDelivery == .posted(event: .mediaServicesReset, generation: 1, status: .ignored))
    #expect(events.lastDelivery?.isMerged == false)
  }

  @Test func noActiveRequestDoesNotArmWakeForTheNextTrack() {
    let events = makeEvents()
    events.start()
    bridge.generation = 0
    source.change(to: 0)
    source.handler?(.willSleep)
    bridge.generation = 2
    source.handler?(.didWake)
    #expect(events.lastDelivery == .skipped(reason: .zeroGeneration))
    #expect(bridge.events.isEmpty)
    source.change(to: 23)
    #expect(bridge.events == [.routeConnected])
    #expect(bridge.generations == [2])
  }

  @Test func failedPostIsNotSuccessAndDoesNotTriggerAnAutomaticRetry() {
    let events = makeEvents()
    events.start()
    source.handler?(.willSleep)
    bridge.statusOverride = 99
    source.handler?(.didWake)
    #expect(events.lastDelivery == .posted(event: .mediaServicesReset, generation: 1, status: .failed))
    #expect(events.lastDelivery?.isMerged == false)
    source.change(to: 33)
    #expect(bridge.events == [.backgrounded, .mediaServicesReset, .routeDisconnected])
    bridge.statusOverride = nil
    source.change(to: 33)
    #expect(bridge.events.suffix(2) == [.routeDisconnected, .routeConnected])
    #expect(events.lastDelivery?.isMerged == true)
  }
}
