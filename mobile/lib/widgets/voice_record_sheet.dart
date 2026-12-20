import 'dart:async';

import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/voice_input_service.dart';
import '../theme/app_theme.dart';

Future<String?> showVoiceRecordSheet(
  BuildContext context, {
  ApiClient? apiClient,
  VoiceInputService? voiceService,
  String prompt = '说说今天的时间和身体状态',
}) {
  return showModalBottomSheet<String>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (context) => _VoiceRecordSheet(
      apiClient: apiClient ?? ApiClient(),
      voiceService: voiceService ?? const MethodChannelVoiceInputService(),
      prompt: prompt,
    ),
  );
}

enum _VoicePhase { starting, recording, transcribing, error }

class _VoiceRecordSheet extends StatefulWidget {
  const _VoiceRecordSheet({
    required this.apiClient,
    required this.voiceService,
    required this.prompt,
  });

  final ApiClient apiClient;
  final VoiceInputService voiceService;
  final String prompt;

  @override
  State<_VoiceRecordSheet> createState() => _VoiceRecordSheetState();
}

class _VoiceRecordSheetState extends State<_VoiceRecordSheet> {
  _VoicePhase _phase = _VoicePhase.starting;
  String? _error;
  int _elapsedSeconds = 0;
  Timer? _timer;
  bool _recordingActive = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_recordingActive) {
      widget.voiceService.cancelRecording();
    }
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _phase = _VoicePhase.starting;
      _error = null;
      _elapsedSeconds = 0;
    });
    try {
      await widget.voiceService.startRecording();
      if (!mounted) {
        await widget.voiceService.cancelRecording();
        return;
      }
      _recordingActive = true;
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsedSeconds++);
        if (_elapsedSeconds >= 59) {
          _finish();
        }
      });
      setState(() => _phase = _VoicePhase.recording);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _VoicePhase.error;
        _error = error.toString();
      });
    }
  }

  Future<void> _finish() async {
    if (_phase != _VoicePhase.recording) return;
    _timer?.cancel();
    _recordingActive = false;
    setState(() {
      _phase = _VoicePhase.transcribing;
      _error = null;
    });
    try {
      final audio = await widget.voiceService.stopRecording();
      final text = await widget.apiClient.transcribeAudio(
        audio.audioBase64,
        mimeType: audio.mimeType,
      );
      if (!mounted) return;
      Navigator.of(context).pop(text);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _VoicePhase.error;
        _error = error.toString();
      });
    }
  }

  Future<void> _cancel() async {
    _timer?.cancel();
    if (_recordingActive) {
      _recordingActive = false;
      await widget.voiceService.cancelRecording();
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  String _formatDuration(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _phase == _VoicePhase.transcribing
                  ? '正在识别语音…'
                  : _phase == _VoicePhase.error
                  ? '暂时无法完成识别'
                  : '正在录音',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              _phase == _VoicePhase.error ? (_error ?? '请重试或改用文字输入。') : widget.prompt,
              style: TextStyle(
                color: _phase == _VoicePhase.error
                    ? AppColors.danger
                    : AppColors.muted,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 28),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
              decoration: BoxDecoration(
                color: _phase == _VoicePhase.recording
                    ? AppColors.accentSoft
                    : AppColors.panelSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _phase == _VoicePhase.recording
                      ? AppColors.accentBorder
                      : AppColors.line,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_phase == _VoicePhase.recording) ...[
                    Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        color: AppColors.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      _formatDuration(_elapsedSeconds),
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        color: AppColors.text,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ] else if (_phase == _VoicePhase.transcribing ||
                      _phase == _VoicePhase.starting) ...[
                    const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      _phase == _VoicePhase.starting ? '准备麦克风…' : '正在转写文字…',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                  ] else ...[
                    const Icon(
                      Icons.mic_off_outlined,
                      size: 20,
                      color: AppColors.danger,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '录音未保存，不会留存音频文件',
                      style: TextStyle(fontSize: 13, color: AppColors.muted),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (_phase == _VoicePhase.error)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _cancel,
                      child: const Text('改用文字输入'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _start,
                      child: const Text('重试录音'),
                    ),
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _phase == _VoicePhase.transcribing
                          ? null
                          : _cancel,
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _phase == _VoicePhase.recording ? _finish : null,
                      child: const Text('完成并识别'),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
