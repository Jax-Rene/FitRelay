import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/motion_widgets.dart';

/// Normalizes raw server/client auth error messages so users consistently see
/// "访问密钥" copy instead of internal "API Key" terminology.
@visibleForTesting
String normalizeLoginErrorMessage(Object error) {
  var message = error.toString().trim();
  message = message.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
  if (message.isEmpty) {
    return '访问密钥验证失败，请重试';
  }
  final hasApiKey = RegExp(
    r'api[\s_-]*key',
    caseSensitive: false,
  ).hasMatch(message);
  if (hasApiKey) {
    message = message.replaceAll(
      RegExp(r'api[\s_-]*key', caseSensitive: false),
      '访问密钥',
    );
    // Remove awkward spaces introduced between Chinese characters and "访问密钥".
    message = message.replaceAllMapped(
      RegExp(r'([\u4e00-\u9fff])\s+访问密钥'),
      (match) => '${match.group(1)}访问密钥',
    );
    message = message.replaceAllMapped(
      RegExp(r'访问密钥\s+([\u4e00-\u9fff])'),
      (match) => '访问密钥${match.group(1)}',
    );
    if (RegExp(r'invalid', caseSensitive: false).hasMatch(message) &&
        !RegExp(r'[\u4e00-\u9fff]').hasMatch(message.replaceAll('访问密钥', ''))) {
      return '访问密钥无效';
    }
  }
  return message;
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onLogin, this.notice});

  final Future<void> Function(String apiKey) onLogin;
  final String? notice;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _controller = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;
  int _errorShakeCount = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading) return;
    final key = _controller.text.trim();
    if (key.isEmpty) {
      setState(() {
        _error = '请输入访问密钥';
        _errorShakeCount++;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.onLogin(key);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = normalizeLoginErrorMessage(error);
        _errorShakeCount++;
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final minHeight = media.size.height - media.padding.vertical - 48;

    return Scaffold(
      body: TrainingFormArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: minHeight > 0 ? minHeight : 0,
            ),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Spacer(flex: 2),
                  StaggeredEntrance(
                    index: 0,
                    child: Column(
                      children: [
                        const Center(
                          child: BrandMark(
                            size: 68,
                            showTile: true,
                            animateEntrance: true,
                          ),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Fitrelay',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: context.colors.text,
                            letterSpacing: -0.6,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '每次来，都知道怎么练。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 15,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(flex: 1),
                  StaggeredEntrance(
                    index: 1,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Divider(height: 1, color: context.colors.line),
                        const SizedBox(height: 24),
                        if (widget.notice != null &&
                            widget.notice!.trim().isNotEmpty) ...[
                          Container(
                            key: const Key('login_notice'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.error.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Theme.of(
                                  context,
                                ).colorScheme.error.withValues(alpha: 0.28),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.info_outline_rounded,
                                  size: 16,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    widget.notice!.trim(),
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.4,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                        Text(
                          '个人访问密钥',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: context.colors.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '输入密钥即可开始训练',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 14),
                        ErrorShake(
                          shakeCount: _errorShakeCount,
                          child: TextField(
                            key: const Key('api_key_input'),
                            controller: _controller,
                            enabled: !_loading,
                            readOnly: _loading,
                            obscureText: _obscure,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.done,
                            scrollPadding: const EdgeInsets.only(bottom: 130),
                            onSubmitted: _loading ? null : (_) => _submit(),
                            onChanged: (_) {
                              if (_loading) return;
                              if (_error != null) {
                                setState(() => _error = null);
                              }
                            },
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: context.colors.text,
                              fontFeatures: AppTextStyles.tabular,
                              letterSpacing: 0.6,
                            ),
                            decoration: InputDecoration(
                              hintText: '输入你的访问密钥',
                              filled: true,
                              fillColor: context.colors.panelSoft,
                              errorText: _error,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 15,
                              ),
                              suffixIcon: IconButton(
                                tooltip: _obscure ? '显示密钥' : '隐藏密钥',
                                onPressed: _loading
                                    ? null
                                    : () =>
                                          setState(() => _obscure = !_obscure),
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 19,
                                  color: context.colors.muted,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  StaggeredEntrance(
                    index: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TactilePress(
                          haptic: true,
                          enabled: !_loading,
                          child: FilledButton(
                            key: const Key('login_submit'),
                            onPressed: _loading ? null : _submit,
                            style: FilledButton.styleFrom(
                              backgroundColor: context.colors.accent,
                              foregroundColor: AppColors.obsidian,
                              disabledBackgroundColor: context.colors.accent
                                  .withValues(alpha: 0.85),
                              disabledForegroundColor: AppColors.obsidian,
                            ),
                            child: _loading
                                ? const Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.2,
                                          color: AppColors.obsidian,
                                        ),
                                      ),
                                      SizedBox(width: 10),
                                      Text('正在验证…'),
                                    ],
                                  )
                                : const Text('进入'),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Center(
                          child: Text(
                            '随时可在个人中心更换密钥',
                            style: TextStyle(
                              color: context.colors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(flex: 1),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
