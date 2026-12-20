import 'package:flutter/services.dart';

class RecordedAudio {
  const RecordedAudio({required this.audioBase64, required this.mimeType});

  final String audioBase64;
  final String mimeType;
}

class VoiceInputException implements Exception {
  const VoiceInputException(this.message, {this.unavailable = false});

  final String message;
  final bool unavailable;

  @override
  String toString() => message;
}

abstract interface class VoiceInputService {
  Future<void> startRecording();
  Future<RecordedAudio> stopRecording();
  Future<void> cancelRecording();
}

class MethodChannelVoiceInputService implements VoiceInputService {
  const MethodChannelVoiceInputService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/voice');

  @override
  Future<void> startRecording() async {
    try {
      await _channel.invokeMethod<bool>('startRecording');
    } on MissingPluginException {
      throw const VoiceInputException(
        '当前环境不支持录音，请改用文字输入。',
        unavailable: true,
      );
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
        'stopRecording',
      );
      final base64 = (result?['audio_base64'] as String?)?.trim() ?? '';
      final mimeType = (result?['mime_type'] as String?)?.trim() ?? 'audio/mp4';
      if (base64.isEmpty) {
        throw const VoiceInputException('没有录制到有效声音，请重试。');
      }
      return RecordedAudio(audioBase64: base64, mimeType: mimeType);
    } on MissingPluginException {
      throw const VoiceInputException(
        '当前环境不支持录音，请改用文字输入。',
        unavailable: true,
      );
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
