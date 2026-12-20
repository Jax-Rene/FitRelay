import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/editorial_widgets.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onLogin});

  final Future<void> Function(String apiKey) onLogin;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _controller = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading) return;
    final key = _controller.text.trim();
    if (key.isEmpty) {
      setState(() => _error = '请输入 API Key');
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
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final minHeight =
        MediaQuery.of(context).size.height -
        MediaQuery.of(context).padding.vertical -
        48;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight > 0 ? minHeight : 0),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      BrandMark(size: 36, showTile: false),
                      SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '随练',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: AppColors.text,
                              letterSpacing: -0.2,
                              height: 1.15,
                            ),
                          ),
                          Text(
                            'FITRELAY',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: AppColors.muted,
                              letterSpacing: 1.8,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                      Spacer(),
                      Text(
                        '训练日志',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.muted,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1, thickness: 1, color: AppColors.line),
                  const Spacer(flex: 2),
                  const CadenceSlashBar(width: 24, height: 5),
                  const SizedBox(height: 18),
                  const Text(
                    '每次来，\n都知道怎么练。',
                    style: TextStyle(
                      fontSize: 36,
                      height: 1.14,
                      fontWeight: FontWeight.w800,
                      color: AppColors.text,
                      letterSpacing: -1.2,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    '输入个人访问密钥进入。所有训练记录仅保存在本机。',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 15,
                      height: 1.55,
                    ),
                  ),
                  const Spacer(flex: 1),
                  const Divider(height: 1, thickness: 1, color: AppColors.line),
                  const SizedBox(height: 22),
                  const Text(
                    'ACCESS KEY',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.muted,
                      letterSpacing: 1.6,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('api_key_input'),
                    controller: _controller,
                    obscureText: _obscure,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submit(),
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.text,
                      fontFeatures: AppTextStyles.tabular,
                      letterSpacing: 0.8,
                    ),
                    decoration: InputDecoration(
                      hintText: '输入你的访问密钥',
                      filled: true,
                      fillColor: AppColors.panel,
                      errorText: _error,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 15,
                      ),
                      suffixIcon: IconButton(
                        tooltip: _obscure ? '显示密钥' : '隐藏密钥',
                        onPressed: () => setState(() => _obscure = !_obscure),
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 19,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    key: const Key('login_submit'),
                    onPressed: _loading ? null : _submit,
                    child: _loading
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('进入'),
                  ),
                  const SizedBox(height: 18),
                  const Center(
                    child: Text(
                      '本机存储 · 可随时在个人中心更换密钥',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
