import AVFoundation
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testNativeBufferSizesDoNotAccumulateDrift() throws {
    for rate in [44_100.0, 48_000.0] {
      let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
      let encoder = try XCTUnwrap(VoicePCM(input: format))
      var inputs = 0
      var outputs = 0
      for frames in [1024, 4096, 2048, 1024, 4096, 512] {
        let count = AVAudioFrameCount(frames)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<frames { samples[i] = 0 }
        let chunk = try XCTUnwrap(encoder.convert(buffer))
        XCTAssertEqual(chunk.level, 0)
        inputs += frames
        outputs += chunk.bytes.count / 2
        let expected = Double(inputs) * Double(VoicePCM.sampleRate) / rate
        XCTAssertEqual(Double(outputs), expected, accuracy: 1.0)
      }
    }
  }

  func testVoiceCaptureUsesIdenticalMonoSamplesForWAVAndLiveInput() throws {
    for rate in [16_000.0, 44_100.0, 48_000.0] {
      let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
      let encoder = try XCTUnwrap(VoicePCM(input: format))
      let frames = AVAudioFrameCount(rate / 10)
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
      buffer.frameLength = frames
      let channels = try XCTUnwrap(buffer.floatChannelData)
      for i in 0..<Int(frames) {
        let sample = Float(sin(2 * Double.pi * 300 * Double(i) / rate) * 0.08)
        channels[0][i] = sample
        channels[1][i] = sample
      }
      var pcm = Data()
      for _ in 0..<10 {
        let converted = try XCTUnwrap(encoder.convert(buffer))
        XCTAssertGreaterThan(converted.level, 0.05)
        XCTAssertLessThanOrEqual(converted.level, 1)
        pcm.append(converted.bytes)
      }
      XCTAssertEqual(pcm.count, 32_000, "rate = \\(rate)")
      let wav = VoicePCM.wav(pcm)
      XCTAssertEqual(wav.count, pcm.count + 44)
      XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
      XCTAssertEqual(String(decoding: wav[8..<16], as: UTF8.self), "WAVEfmt ")
      XCTAssertEqual(Array(wav[20..<28]), [1, 0, 1, 0, 128, 62, 0, 0])
      XCTAssertEqual(Array(wav[32..<36]), [2, 0, 16, 0])
      XCTAssertEqual(String(decoding: wav[36..<40], as: UTF8.self), "data")
      XCTAssertEqual(wav[44...], pcm)
      let dataLength = wav[40..<44].reversed().reduce(0) { ($0 << 8) + Int($1) }
      XCTAssertEqual(dataLength, pcm.count)
    }
  }
}
