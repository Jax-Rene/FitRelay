import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

class RecordedAudio {
  const RecordedAudio({required this.audioBase64, required this.mimeType});

  final String audioBase64;
  final String mimeType;

  /// Both native implementations wrap 16 kHz mono PCM in a 44-byte WAV
  /// header. Only append a short, verified suffix to the live transcription.
  /// A gap or any other audio format must use the full-file endpoint.
  Uint8List? remainingPcm(Uint8List sent) {
    if (mimeType != 'audio/wav' || sent.isEmpty) return null;
    final Uint8List wav;
    try {
      wav = base64Decode(audioBase64);
    } on FormatException {
      return null;
    }
    final end = 44 + sent.length;
    if (wav.length < end || wav.length - end > 16000) return null;
    final header = ByteData.sublistView(wav);
    if (header.getUint32(0) != 0x52494646 || // RIFF
        header.getUint32(8) != 0x57415645 || // WAVE
        header.getUint32(36) != 0x64617461 || // data
        header.getUint32(40, Endian.little) != wav.length - 44) {
      return null;
    }
    for (var i = 0; i < sent.length; i++) {
      if (sent[i] != wav[i + 44]) return null;
    }
    return Uint8List.sublistView(wav, end);
  }
}

class VoiceAudioChunk {
  const VoiceAudioChunk({required this.level, required this.pcmBase64});

  /// Normalized mic amplitude in `[0.0, 1.0]`.
  final double level;

  /// Raw 16kHz mono 16-bit LE PCM chunk encoded as base64.
  final String pcmBase64;
}

class VoiceInputException implements Exception {
  const VoiceInputException(this.message, {this.unavailable = false});

  final String message;
  final bool unavailable;

  @override
  String toString() => message;
}

abstract interface class VoiceInputService {
  Stream<VoiceAudioChunk> get audioStream;
  Future<void> startRecording();
  Future<RecordedAudio> stopRecording();
  Future<void> cancelRecording();
}

class MethodChannelVoiceInputService implements VoiceInputService {
  const MethodChannelVoiceInputService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/voice');
  static const _events = EventChannel('ai.suilian.suilian_ai/voice_events');

  @override
  Stream<VoiceAudioChunk> get audioStream => _events
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) {
        final map = Map<Object?, Object?>.from(event as Map);
        final level = ((map['level'] as num?)?.toDouble() ?? 0.0).clamp(
          0.0,
          1.0,
        );
        final pcm = (map['pcm_base64'] as String?) ?? '';
        return VoiceAudioChunk(level: level, pcmBase64: pcm);
      })
      .handleError((_) {});

  @override
  Future<void> startRecording() async {
    try {
      await _channel.invokeMethod<bool>('startStreamingRecording');
    } on MissingPluginException {
      throw const VoiceInputException('当前环境不支持录音，请改用文字输入。', unavailable: true);
    } on PlatformException catch (error) {
      throw VoiceInputException(
        error.message ?? '无法启动录音，请检查麦克风权限。',
        unavailable: error.code == 'UNAVAILABLE',
      );
    }
  }

  @override
  Future<RecordedAudio> stopRecording() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'stopStreamingRecording',
      );
      final base64 = (result?['audio_base64'] as String?)?.trim() ?? '';
      final mimeType = (result?['mime_type'] as String?)?.trim() ?? 'audio/wav';
      if (base64.isEmpty) {
        throw const VoiceInputException('没有录制到有效声音，请重试。');
      }
      return RecordedAudio(audioBase64: base64, mimeType: mimeType);
    } on MissingPluginException {
      throw const VoiceInputException('当前环境不支持录音，请改用文字输入。', unavailable: true);
    } on PlatformException catch (error) {
      throw VoiceInputException(error.message ?? '录音结束失败，请重试。');
    }
  }

  @override
  Future<void> cancelRecording() async {
    try {
      await _channel.invokeMethod<void>('cancelRecording');
    } catch (_) {}
  }
}
