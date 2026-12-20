import 'package:flutter/services.dart';

class VoiceRecognitionResult {
  const VoiceRecognitionResult({
    this.transcript,
    this.unavailable = false,
    this.cancelled = false,
    this.errorMessage,
  });

  final String? transcript;
  final bool unavailable;
  final bool cancelled;
  final String? errorMessage;

  bool get hasText => transcript != null && transcript!.trim().isNotEmpty;
}

abstract interface class VoiceInputService {
  Future<VoiceRecognitionResult> listen({String prompt = '说说今天的时间和状态'});
}

class MethodChannelVoiceInputService implements VoiceInputService {
  const MethodChannelVoiceInputService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/voice');

  @override
  Future<VoiceRecognitionResult> listen({
    String prompt = '说说今天的时间和状态',
  }) async {
    try {
      final text = await _channel.invokeMethod<String>('recognizeSpeech', {
        'prompt': prompt,
      });
      if (text == null || text.trim().isEmpty) {
        return const VoiceRecognitionResult(cancelled: true);
      }
      return VoiceRecognitionResult(transcript: text.trim());
    } on MissingPluginException {
      return const VoiceRecognitionResult(
        unavailable: true,
        errorMessage: '当前环境暂不支持语音识别，已切换为文字与快捷选项。',
      );
    } on PlatformException catch (error) {
      return VoiceRecognitionResult(
        unavailable: error.code == 'UNAVAILABLE',
        errorMessage: error.message ?? '语音识别暂时不可用，已切换为文字输入。',
      );
    }
  }
}
