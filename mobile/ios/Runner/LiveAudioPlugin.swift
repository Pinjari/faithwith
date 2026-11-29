import AVFoundation
import Flutter

final class LiveAudioPlugin: NSObject, FlutterPlugin {
  private static let sampleRate = 24_000
  private static let backlogSeconds = 20
  private static let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

  private struct Reply {
    var start: AVAudioFramePosition?
    var end: AVAudioFramePosition = 0
    var reportedFrames: AVAudioFramePosition = 0
    var waitingForDrain = false
  }

  private let channel: FlutterMethodChannel
  private let session = AVAudioSession.sharedInstance()
  private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions, Double)?
  private var engine: AVAudioEngine?
  private let player = AVAudioPlayerNode()
  private var observers: [NSObjectProtocol] = []
  private var ticker: Timer?
  private var generation = 0
  private var preference = "auto"
  private var currentTurn: Int?
  private var replies: [Int: Reply] = [:]
  private var tailFrame: AVAudioFramePosition = 0
  private var playedThrough: AVAudioFramePosition = 0
  private var queuedFrames = 0
  private var playedFrames = 0
  private var droppedChunks = 0

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "christian_companion/live_audio", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(LiveAudioPlugin(channel: channel), channel: channel)
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    do {
      switch call.method {
      case "start":
        guard args?["sampleRate"] as? Int == Self.sampleRate else {
          result(FlutterError(code: "sample_rate", message: "Expected 24 kHz PCM playback.", details: nil))
          return
        }
        try start()
      case "beginReply":
        if engine != nil, let turn = args?["turnId"] as? Int {
          if let previous = currentTurn, previous != turn {
            replies[previous]?.waitingForDrain = true
          }
          currentTurn = turn
          replies[turn] = Reply()
        }
      case "feed":
        if let chunk = call.arguments as? FlutterStandardTypedData {
          try feed(chunk.data)
        }
      case "clear": clear()
      case "waitForPlaybackDrain":
        if engine != nil, let turn = args?["turnId"] as? Int {
          var reply = replies[turn] ?? Reply()
          reply.waitingForDrain = true
          replies[turn] = reply
          publishProgress()
        }
      case "setRoutePreference":
        if engine != nil, let value = args?["preference"] as? String,
           ["auto", "speaker", "bluetooth", "headset"].contains(value) {
          try selectRoute(value)
        }
      case "echoCancellationAvailable":
        // Keep Flutter's duplex guard active across hardware and simulator routes.
        result(false)
        return
      case "outputRoute":
        result(Self.routeName(session.currentRoute.outputs.first?.portType))
        return
      case "playbackHealth":
        result([
          "queuedMs": queuedFrames * 1000 / Self.sampleRate,
          "capMs": Self.backlogSeconds * 1000,
          "playedMs": playedFrames * 1000 / Self.sampleRate,
          "droppedChunks": droppedChunks,
        ])
        return
      case "release": release()
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    } catch {
      if call.method == "start" {
        release()
      }
      if call.method == "start" || call.method == "feed" {
        channel.invokeMethod("playbackFailed", arguments: nil)
      }
      result(FlutterError(code: "live_audio", message: "Live Talk audio is unavailable.", details: nil))
    }
  }

  private func start() throws {
    guard engine == nil else { return }
    previousSession = (session.category, session.mode, session.categoryOptions, session.preferredSampleRate)
    try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
    try session.setPreferredSampleRate(16_000)
    try session.setActive(true)
    let engine = AVAudioEngine()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: Self.format)
    self.engine = engine
    playedFrames = 0
    droppedChunks = 0
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
        self?.publishRoute()
      },
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] notification in
        if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
          self?.failPlayback()
        }
      },
      center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
        // iOS can discard scheduled buffers when the output format changes.
        if let self, self.queuedFrames > 0, self.engine?.isRunning == false {
          self.failPlayback()
        }
      },
    ]
    let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
      self?.publishProgress()
    }
    RunLoop.main.add(timer, forMode: .common)
    ticker = timer
    publishRoute()
  }

  private func feed(_ data: Data) throws {
    guard let engine, let turn = currentTurn, var reply = replies[turn],
          !data.isEmpty, data.count.isMultiple(of: 2) else { return }
    let frames = data.count / 2
    guard frames <= Self.sampleRate * Self.backlogSeconds - queuedFrames else {
      droppedChunks += 1
      return
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(frames)),
          let samples = buffer.floatChannelData?[0] else { return }
    buffer.frameLength = AVAudioFrameCount(frames)
    data.withUnsafeBytes { bytes in
      for index in 0..<frames {
        let offset = index * 2
        let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        samples[index] = Float(Int16(bitPattern: bits)) / 32_768
      }
    }
    if !engine.isRunning { try engine.start() }
    let startFrame = max(tailFrame, playerFrame)
    let endFrame = startFrame + AVAudioFramePosition(frames)
    if reply.start == nil { reply.start = startFrame }
    reply.end = endFrame
    replies[turn] = reply
    tailFrame = endFrame
    queuedFrames += frames
    let generation = self.generation
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.generation == generation else { return }
        self.queuedFrames -= frames
        self.playedFrames += frames
        self.playedThrough = max(self.playedThrough, endFrame)
        self.publishProgress()
      }
    }
    if !player.isPlaying { player.play() }
  }

  private var playerFrame: AVAudioFramePosition {
    guard player.isPlaying, let time = player.lastRenderTime,
          let position = player.playerTime(forNodeTime: time) else { return 0 }
    return position.sampleTime
  }

  private func publishProgress() {
    let frame = max(playedThrough, playerFrame)
    for turn in replies.keys.sorted() {
      guard var reply = replies[turn] else { continue }
      if let start = reply.start {
        let progress = min(frame, reply.end) - start
        if progress > reply.reportedFrames {
          if reply.reportedFrames == 0 {
            channel.invokeMethod("speechAudible", arguments: ["turnId": turn])
          }
          reply.reportedFrames = progress
          replies[turn] = reply
          channel.invokeMethod("playbackProgress", arguments: [
            "turnId": turn, "playedMs": progress * 1000 / Int64(Self.sampleRate),
          ])
        }
      }
      if reply.waitingForDrain, reply.start == nil || playedThrough >= reply.end {
        replies.removeValue(forKey: turn)
        channel.invokeMethod("playbackDrained", arguments: ["turnId": turn])
      }
    }
  }

  private func clear() {
    // stop() completes cancelled buffers too, so invalidate their callbacks first.
    generation += 1
    player.stop()
    replies.removeAll()
    currentTurn = nil
    tailFrame = 0
    playedThrough = 0
    queuedFrames = 0
  }

  private func failPlayback() {
    guard engine != nil else { return }
    clear()
    channel.invokeMethod("playbackFailed", arguments: nil)
  }

  private func release() {
    ticker?.invalidate()
    ticker = nil
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers.removeAll()
    clear()
    engine?.stop()
    engine?.detach(player)
    engine = nil
    preference = "auto"
    if let (category, mode, options, rate) = previousSession {
      previousSession = nil
      try? session.overrideOutputAudioPort(.none)
      try? session.setPreferredInput(nil)
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(category, mode: mode, options: options)
      try? session.setPreferredSampleRate(rate)
    }
  }

  private func selectRoute(_ value: String) throws {
    let input = session.availableInputs?.first { Self.routeName($0.portType) == value }
    if value == "speaker" {
      try session.setPreferredInput(nil)
      try session.overrideOutputAudioPort(.speaker)
    } else if value == "auto" || input != nil {
      try session.overrideOutputAudioPort(.none)
      try session.setPreferredInput(input)
    } else {
      return
    }
    preference = value
    publishRoute()
  }

  private func publishRoute() {
    guard engine != nil else { return }
    let connected = (session.availableInputs ?? []).map { Self.routeName($0.portType) }
    channel.invokeMethod("routeChanged", arguments: [
      "route": Self.routeName(session.currentRoute.outputs.first?.portType),
      "input": Self.routeName(session.currentRoute.inputs.first?.portType),
      "available": ["speaker"] + ["bluetooth", "headset"].filter { connected.contains($0) },
      "preference": preference,
    ])
  }

  private static func routeName(_ port: AVAudioSession.Port?) -> String {
    switch port {
    case .builtInSpeaker: return "speaker"
    case .builtInReceiver, .builtInMic: return "earpiece"
    case .bluetoothHFP, .bluetoothLE, .bluetoothA2DP: return "bluetooth"
    case .headphones, .headsetMic, .usbAudio: return "headset"
    default: return "unknown"
    }
  }
}
