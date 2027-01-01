import AVFoundation
import Flutter
import UIKit

/// Live transcription accepts signed 16-bit mono PCM at 16 kHz. Keep that
/// same signal in memory so a dropped socket can fall back to a WAV request.
final class VoicePCM {
  static let sampleRate = 16_000
  static let byteLimit = sampleRate * 2 * 60
  private let converter: AVAudioConverter

  init?(input: AVAudioFormat) {
    guard input.sampleRate > 0, input.channelCount > 0,
          let mono = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                   sampleRate: Double(Self.sampleRate),
                                   channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: input, to: mono) else { return nil }
    // No pre-roll for a live tap. Asking for more than one input block
    // lets the resampler retain part of the last syllable on release.
    converter.primeMethod = .none
    self.converter = converter
  }

  // Called on the input tap. Only owned sample bytes cross to the main queue.
  func convert(_ input: AVAudioPCMBuffer) -> (bytes: Data, level: Double)? {
    guard input.format == converter.inputFormat else { return nil }
    let capacity = ceil(Double(input.frameLength) * Double(Self.sampleRate) / input.format.sampleRate)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                        frameCapacity: AVAudioFrameCount(capacity)) else { return nil }
    var consumed = false
    var error: NSError?
    let status = converter.convert(to: buffer, error: &error) { _, state in
      if consumed {
        state.pointee = .noDataNow
        return nil
      }
      consumed = true
      state.pointee = .haveData
      return input
    }
    guard status != .error, let samples = buffer.int16ChannelData?[0] else { return nil }
    let count = Int(buffer.frameLength)
    var power = 0.0
    for i in 0..<count {
      let value = Double(samples[i]) / 32768
      power += value * value
    }
    let level = min(1, 4.2 * sqrt(power / Double(max(1, count))))
    return (Data(bytes: samples, count: count * 2), level)
  }

  static func wav(_ pcm: Data) -> Data {
    var out = Data(capacity: pcm.count + 44)
    func append<T: FixedWidthInteger>(_ n: T) {
      var field = n.littleEndian
      withUnsafeBytes(of: &field) { out.append(contentsOf: $0) }
    }
    out.append(contentsOf: "RIFF".utf8)
    append(UInt32(pcm.count + 36))
    out.append(contentsOf: "WAVEfmt ".utf8)
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(sampleRate))
    append(UInt32(sampleRate * 2))
    append(UInt16(2))
    append(UInt16(16))
    out.append(contentsOf: "data".utf8)
    append(UInt32(pcm.count))
    out.append(pcm)
    return out
  }
}

final class VoiceInputPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var engine: AVAudioEngine?
  private var pcm = Data()
  private var events: FlutterEventSink?
  private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode,
                                 AVAudioSession.CategoryOptions)?

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = VoiceInputPlugin()
    let methods = FlutterMethodChannel(name: "ai.suilian.suilian_ai/voice",
                                       binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: methods)
    let channel = FlutterEventChannel(name: "ai.suilian.suilian_ai/voice_events",
                                      binaryMessenger: registrar.messenger())
    channel.setStreamHandler(plugin)
    let center = NotificationCenter.default
    center.addObserver(plugin, selector: #selector(interrupted(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(plugin, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    events = nil
    return nil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startStreamingRecording", "startRecording":
      start(result)
    case "stopStreamingRecording", "stopRecording":
      let audio = pcm
      reset()
      guard audio.count >= 3200 else {
        result(FlutterError(code: "TOO_SHORT", message: "没有录到完整语音，请重新按住说话", details: nil))
        return
      }
      result(["audio_base64": VoicePCM.wav(audio).base64EncodedString(), "mime_type": "audio/wav"])
    case "cancelRecording":
      reset()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(_ result: @escaping FlutterResult) {
    guard engine == nil else {
      result(FlutterError(code: "BUSY", message: "正在录音", details: nil))
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      break
    case .notDetermined:
      // A system permission sheet interrupts the original press. Never open
      // the microphone after the finger has already been released.
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          result(FlutterError(code: granted ? "RETRY" : "PERMISSION_DENIED",
                              message: granted ? "麦克风已开启，请重新按住说话" : "请在设置中允许使用麦克风",
                              details: nil))
        }
      }
      return
    default:
      result(FlutterError(code: "PERMISSION_DENIED", message: "请在设置中允许使用麦克风", details: nil))
      return
    }

    let session = AVAudioSession.sharedInstance()
    previousCategory = (session.category, session.mode, session.categoryOptions)
    do {
      try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP])
      try session.setActive(true)
      let recorder = AVAudioEngine()
      let node = recorder.inputNode
      let input = node.outputFormat(forBus: 0)
      guard let encoder = VoicePCM(input: input) else {
        reset()
        result(FlutterError(code: "UNAVAILABLE", message: "当前麦克风不可用，请改用文字输入", details: nil))
        return
      }
      engine = recorder
      node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(input.sampleRate / 10), format: nil) {
        [weak self, weak recorder] buffer, _ in
        let chunk = encoder.convert(buffer)
        DispatchQueue.main.async {
          guard let self = self, let recorder = recorder, self.engine === recorder else { return }
          guard let chunk = chunk else {
            self.reset()
            return
          }
          guard !chunk.bytes.isEmpty else { return }
          if self.pcm.count + chunk.bytes.count > VoicePCM.byteLimit {
            self.reset()
            return
          }
          self.pcm.append(chunk.bytes)
          self.events?(["event": "chunk", "level": chunk.level,
                        "pcm_base64": chunk.bytes.base64EncodedString()])
        }
      }
      try recorder.start()
      result(true)
    } catch {
      reset()
      result(FlutterError(code: "RECORD_FAILED", message: "无法启动麦克风，请稍后重试", details: nil))
    }
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    NotificationCenter.default.removeObserver(self)
    events = nil
    reset()
  }

  @objc private func interrupted(_ notification: Notification) {
    if !Thread.isMainThread {
      DispatchQueue.main.async { [weak self] in self?.reset() }
      return
    }
    reset()
  }

  private func reset() {
    if let active = engine {
      engine = nil
      active.inputNode.removeTap(onBus: 0)
      active.stop()
    }
    pcm = Data()
    if let previous = previousCategory {
      previousCategory = nil
      let session = AVAudioSession.sharedInstance()
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
    }
  }
}
