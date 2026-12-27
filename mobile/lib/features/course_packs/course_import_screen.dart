import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/course_import.dart';
import '../../models/course_pack.dart';
import '../../models/set_timer.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/course_photo.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import 'import_movement_editor.dart';

class CourseImportScreen extends StatefulWidget {
  const CourseImportScreen({
    super.key,
    required this.client,
    required this.store,
    this.pickPhotos,
    this.onPendingSync,
  });

  final ApiClient client;
  final VoidCallback? onPendingSync;
  final FitRelayStore store;
  final Future<List<XFile>> Function(int limit)? pickPhotos;

  @override
  State<CourseImportScreen> createState() => _CourseImportScreenState();
}

class _CourseImportScreenState extends State<CourseImportScreen> {
  final _text = TextEditingController();
  final _photos = <Uint8List>[];
  final _epoch = AccountPreferences.currentEpoch;
  final _scroll = ScrollController();
  List<ImportDraft> _drafts = [];
  List<int> _lessonNumbers = [];
  int _index = 0;
  int _saved = 0;
  int _request = 0;
  bool _saving = false;
  bool _editing = false;
  bool _checkingName = false;
  bool _picking = false;
  bool _reading = false;
  String? _error;

  bool get _current => mounted && _epoch == AccountPreferences.currentEpoch;
  bool get _busy => _reading || _saving || _picking || _editing;
  ImportDraft get _draft => _drafts[_index];
  bool get _review => _drafts.isNotEmpty;
  bool get _canRead => _photos.isNotEmpty || _text.text.trim().isNotEmpty;

  @override
  void dispose() {
    _request++;
    _photos.clear();
    _scroll.dispose();
    _text.dispose();
    super.dispose();
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<List<XFile>> _pickPhotos(int limit) async {
    final picker = ImagePicker();
    if (limit == 1) {
      final file = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2400,
        maxHeight: 2560,
        imageQuality: 92,
        requestFullMetadata: false,
      );
      return file == null ? [] : [file];
    }
    return picker.pickMultiImage(
      limit: limit,
      maxWidth: 2400,
      maxHeight: 2560,
      imageQuality: 92,
      requestFullMetadata: false,
    );
  }

  Future<void> _choose() async {
    if (_busy || !_current || _photos.length >= 4) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final limit = 4 - _photos.length;
      final chosen =
          await (widget.pickPhotos?.call(limit) ?? _pickPhotos(limit));
      if (!_current) return;
      final prepared = <Uint8List>[];
      for (final file in chosen.take(limit)) {
        prepared.add(await prepareCoursePhoto(file));
        if (!_current) return;
      }
      setState(() {
        _photos.addAll(prepared);
        if (chosen.length > limit) _error = '最多选 4 张，已保留前 4 张';
      });
    } on FormatException catch (e) {
      if (_current) setState(() => _error = e.message);
    } catch (_) {
      if (_current) setState(() => _error = '未能读取图片，请重新选择，或粘贴课程文字');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _recognize() async {
    if (!_current || _busy || !_canRead) return;
    FocusScope.of(context).unfocus();
    final id = ++_request;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final results = await widget.client.recognizeCourses(
        text: _text.text.trim(),
        jpegImages: _photos.map(base64Encode).toList(),
      );
      if (!_current || _request != id) return;
      if (results.isEmpty) throw const ApiException('没有识别到动作，请补充文字或更换图片', 422);
      _top();
      setState(() {
        _drafts = List.of(results);
        _lessonNumbers = List.generate(results.length, (i) => i + 1);
        _index = 0;
      });
    } on ApiException catch (e) {
      if (_current && id == _request) setState(() => _error = e.message);
    } catch (_) {
      if (_current && id == _request) setState(() => _error = '识别未完成，请检查网络后重试');
    } finally {
      if (mounted && id == _request) setState(() => _reading = false);
    }
  }

  WidgetBuilder _sessionDialog(WidgetBuilder builder) =>
      (ctx) => ValueListenableBuilder<int>(
        valueListenable: AccountPreferences.epochChanges,
        builder: (context, epoch, _) {
          if (_current && _epoch == epoch) return builder(context);
          return AlertDialog(
            content: const Text('登录已变化，请返回重新导入'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('返回'),
              ),
            ],
          );
        },
      );

  Future<bool> _confirm(String title, String body, String action) async {
    return await showDialog<bool>(
          context: context,
          builder: _sessionDialog(
            (ctx) => AlertDialog(
              title: Text(title),
              content: Text(body),
              scrollable: true,
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(88, 48),
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(action),
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  Future<void> _save() async {
    if (!_current || _busy || !_review) return;
    final draft = _draft;
    if (!draft.ready) {
      final i = draft.movements.indexWhere((m) => m.issue != null);
      if (i != -1) {
        await _edit(i);
        return;
      }
      setState(
        () =>
            _error = draft.movements.isEmpty ? '请至少添加一个动作' : '请填写课程包名称，最多 60 字',
      );
      _top();
      return;
    }
    setState(() {
      _saving = true;
      _checkingName = true;
      _error = null;
    });
    try {
      final name = draft.name.trim();
      final old = await widget.store.loadCoursePacks();
      if (!_current) return;
      if (old.any((p) => p.name == name)) {
        final proceed = await _confirm(
          '已有同名课程包',
          '原课程包会保留。这次会另存一个「$name」。',
          '另存一份',
        );
        if (!proceed || !_current) return;
      }
      setState(() => _checkingName = false);
      final now = DateTime.now();
      final pack = WorkoutCoursePack(
        id: 'pack_${now.microsecondsSinceEpoch}',
        name: name,
        exercises: draft.exercises,
        createdAtMs: now.millisecondsSinceEpoch,
        updatedAtMs: now.millisecondsSinceEpoch,
      );
      await widget.store.saveCoursePack(pack);
      if (!_current) return;
      final stored = await widget.store.loadCoursePacks();
      if (!mounted || !_current) return;
      if (!stored.any((p) => p.id == pack.id)) {
        throw StateError('course not persisted');
      }
      if (widget.store.hasRemoteSync && !widget.store.lastMutationSynced) {
        widget.onPendingSync?.call();
      }
      _saved++;
      if (_drafts.length == 1) {
        Navigator.of(context).pop(_saved);
        return;
      }
      setState(() {
        _drafts.removeAt(_index);
        _lessonNumbers.removeAt(_index);
        _index = _index.clamp(0, _drafts.length - 1);
      });
      _top();
    } catch (_) {
      if (_current) setState(() => _error = '未能确认保存，内容仍在，请核对后重试');
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _checkingName = false;
        });
      }
    }
  }

  Future<void> _edit([int? index]) async {
    if (!_current || _busy) return;
    final draft = _draft;
    if (index == null && draft.movements.length >= 20) return;
    _editing = true;
    late final ImportMovement? result;
    try {
      result = await Navigator.push<ImportMovement>(
        context,
        MaterialPageRoute(
          builder: (_) => ImportMovementEditor(
            store: widget.store,
            movement: index == null ? null : draft.movements[index],
          ),
        ),
      );
    } finally {
      _editing = false;
    }
    if (result == null || !_current || !_review || _draft != draft) return;
    final ImportMovement changed = result;
    if (index == null && draft.movements.length >= 20) return;
    setState(() {
      if (index == null) {
        draft.movements.add(changed);
      } else {
        draft.movements[index] = changed;
      }
      _error = null;
    });
  }

  Future<void> _back() async {
    if (_saving || _picking) return;
    if (_review) {
      if (!await _confirm('返回导入页？', '会保留截图和原文，放弃尚未保存的修改。', '返回修改') ||
          !_current) {
        return;
      }
      setState(() {
        _drafts = [];
        _lessonNumbers = [];
        _index = 0;
        _error = null;
      });
      _top();
    } else if (mounted) {
      _request++;
      Navigator.of(context).pop(_saved);
    }
  }

  Future<void> _viewPhoto(int i) async {
    await showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: _sessionDialog(
        (ctx) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                maxScale: 6,
                child: Image.memory(_photos[i], fit: BoxFit.contain),
              ),
              Align(
                alignment: Alignment.topRight,
                child: SafeArea(
                  child: IconButton(
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                    ),
                    tooltip: '关闭原图',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _photoStrip({required bool editable}) {
    final c = context.colors;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final (i, image) in _photos.indexed)
          SizedBox(
            width: 84,
            height: 104,
            child: Stack(
              fit: StackFit.expand,
              children: [
                InkWell(
                  onTap: () => _viewPhoto(i),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.memory(
                      image,
                      fit: BoxFit.cover,
                      cacheWidth: 200,
                      semanticLabel: '查看第 ${i + 1} 张截图',
                    ),
                  ),
                ),
                if (editable)
                  Align(
                    alignment: Alignment.topRight,
                    child: IconButton(
                      tooltip: '移除第 ${i + 1} 张截图',
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black54,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _photos.removeAt(i);
                              _error = null;
                            }),
                      icon: const Icon(Icons.close_rounded, size: 17),
                    ),
                  ),
              ],
            ),
          ),
        if (editable && _photos.length < 4)
          SizedBox(
            width: 84,
            height: 104,
            child: OutlinedButton(
              onPressed: _busy ? null : _choose,
              style: OutlinedButton.styleFrom(
                foregroundColor: c.text,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Icon(Icons.add_rounded, semanticLabel: '继续添加截图'),
            ),
          ),
      ],
    );
  }

  Widget _source({required bool editable}) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!editable)
          Text(
            '原始资料',
            style: TextStyle(
              color: c.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        if (!editable) const SizedBox(height: 12),
        if (_photos.isNotEmpty && !editable)
          for (final (i, photo) in _photos.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Material(
                color: c.panel,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _viewPhoto(i),
                  child: Stack(
                    children: [
                      Image.memory(
                        photo,
                        cacheWidth:
                            (MediaQuery.sizeOf(context).width *
                                    0.4 *
                                    MediaQuery.devicePixelRatioOf(context))
                                .round()
                                .clamp(320, 1200),
                        width: double.infinity,
                        fit: BoxFit.fitWidth,
                        semanticLabel: '放大第 ${i + 1} 张截图',
                      ),
                      const Positioned(
                        top: 10,
                        right: 10,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(
                              Icons.open_in_full_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
        else if (_photos.isNotEmpty)
          _photoStrip(editable: true)
        else if (editable)
          Material(
            color: c.accentSoft,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(color: c.accentBorder),
            ),
            child: InkWell(
              onTap: _busy ? null : _choose,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 32,
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 35,
                      color: c.accent,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _picking ? '正在处理图片…' : '选择课程截图',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '可选 1–4 张，按顺序识别',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: c.textSecondary, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (editable) ...[
          const SizedBox(height: 24),
          Text(
            '课程文字',
            style: TextStyle(
              color: c.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 9),
          TextField(
            controller: _text,
            readOnly: _busy,
            minLines: 4,
            maxLines: 9,
            maxLength: 6000,
            buildCounter:
                (
                  _, {
                  required currentLength,
                  required isFocused,
                  required maxLength,
                }) => currentLength == 0
                ? null
                : Text('$currentLength / $maxLength'),
            onChanged: (_) => setState(() => _error = null),
            style: const TextStyle(fontSize: 15, height: 1.55),
            decoration: InputDecoration(
              filled: true,
              fillColor: c.panel,
              contentPadding: const EdgeInsets.all(16),
              hintText:
                  '可只粘贴文字，也可补充截图信息\n例如  杠铃卧推 3 组 × 10 次，40 kg\n平板支撑 2 组，每组 45 秒',
              hintStyle: TextStyle(color: c.muted, height: 1.55, fontSize: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline_rounded, color: c.muted, size: 16),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '点「开始识别」后，所选资料会发送给服务端和 AI 服务商。请先遮住无关的个人信息。',
                  style: TextStyle(color: c.muted, fontSize: 12, height: 1.55),
                ),
              ),
            ],
          ),
        ] else if (_text.text.trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          SelectableText(
            _text.text.trim(),
            style: TextStyle(color: c.textSecondary, height: 1.55),
          ),
        ],
      ],
    );
  }

  String _summary(ImportMovement m) {
    final reps = m.repsMin == m.repsMax
        ? '${m.repsMin} 次'
        : '${m.repsMin}–${m.repsMax} 次';
    return [
      m.sets > 0 ? '${m.sets} 组' : '组数待补',
      if (m.timed)
        m.seconds > 0 ? formatSetDuration(m.seconds) : '时长待补'
      else
        m.repsMin > 0 ? reps : '次数待补',
      if (m.loadKg != null)
        m.loadKg == 0
            ? '自重'
            : '${m.loadKg.toString().replaceFirst(RegExp(r"\.0$"), "")} kg',
      if ((m.restSeconds ?? 0) > 0) '休息 ${m.restSeconds} 秒',
    ].join(' · ');
  }

  Widget _movement(int index) {
    final m = _draft.movements[index];
    final c = context.colors;
    final issue = m.issue;
    return Material(
      color: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: issue != null ? c.amber : c.cardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _saving ? null : () => _edit(index),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 3, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${index + 1}'.padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: issue != null ? c.amber : c.muted,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.displayName,
                      style: TextStyle(
                        color: c.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (m.name != m.displayName)
                      Text(
                        '原文 · ${m.name}',
                        style: TextStyle(color: c.muted, fontSize: 12),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      _summary(m),
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13,
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        m.muscle,
                        if (m.kind == ImportKind.cardio) '计时' else m.kind.label,
                        if (m.slug == null) '自定义',
                      ].join(' · '),
                      style: TextStyle(color: c.muted, fontSize: 12),
                    ),
                    if (issue != null || m.note.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          issue ?? m.note,
                          style: TextStyle(
                            fontSize: 13,
                            color: c.amber,
                            height: 1.4,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '调整第 ${index + 1} 个动作',
                enabled: !_saving,
                onSelected: (action) {
                  if (action == 'edit') {
                    _edit(index);
                    return;
                  }
                  setState(() {
                    final list = _draft.movements;
                    final row = list.removeAt(index);
                    if (action == 'up') list.insert(index - 1, row);
                    if (action == 'down') list.insert(index + 1, row);
                    _error = null;
                  });
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('编辑动作')),
                  if (index > 0)
                    const PopupMenuItem(value: 'up', child: Text('上移')),
                  if (index < _draft.movements.length - 1)
                    const PopupMenuItem(value: 'down', child: Text('下移')),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text('移除动作', style: TextStyle(color: c.danger)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _reviewPanel({required bool wide}) {
    final c = context.colors;
    final draft = _draft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_saved > 0) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              '已保存 $_saved 节 · 还需核对 ${_drafts.length} 节',
              style: TextStyle(
                color: c.accent,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (_drafts.length > 1) ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final (i, _) in _drafts.indexed)
                ChoiceChip(
                  selected: _index == i,
                  label: Text('第 ${_lessonNumbers[i]} 节'),
                  onSelected: _saving
                      ? null
                      : (_) => setState(() {
                          _index = i;
                          _error = null;
                        }),
                ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        TextFormField(
          key: ObjectKey(draft),
          initialValue: draft.name,
          readOnly: _saving,
          maxLength: 60,
          decoration: const InputDecoration(
            labelText: '课程包名称',
            counterText: '',
            border: OutlineInputBorder(),
          ),
          onChanged: (name) => setState(() {
            draft.name = name;
            _error = null;
          }),
        ),
        const SizedBox(height: 14),
        if (!wide && _photos.isNotEmpty) ...[
          _photoStrip(editable: false),
          const SizedBox(height: 14),
        ],
        Text(
          '${draft.movements.length} 个动作 · 点按可修改',
          style: TextStyle(
            color: c.text,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '未填重量可在训练时设置，未填休息按 0 秒处理。保存只新增课程包，不会写入训练历史。',
          style: TextStyle(color: c.muted, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 14),
        for (final (index, _) in draft.movements.indexed) ...[
          _movement(index),
          const SizedBox(height: 10),
        ],
        if (draft.movements.length < 20)
          OutlinedButton.icon(
            onPressed: _saving ? null : () => _edit(),
            icon: const Icon(Icons.add_rounded),
            label: const Text('补充动作'),
          ),
        if (!wide && _text.text.trim().isNotEmpty)
          ExpansionTile(
            title: const Text('查看原文'),
            children: [SelectableText(_text.text.trim())],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: AccountPreferences.epochChanges,
    builder: (context, epoch, _) => epoch == _epoch
        ? _contents(context)
        : Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('登录已变化，请返回重新导入')),
          ),
  );

  Widget _contents(BuildContext context) {
    final c = context.colors;
    final review = _review;
    final needsEdit = review && _draft.movements.any((m) => m.issue != null);
    return PopScope<int>(
      canPop: !review && !_saving && !_picking && _saved == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(review ? '核对课程' : 'AI 导入'),
          leading: IconButton(
            tooltip: '返回',
            onPressed: (_saving || _picking) ? null : _back,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          actions: [
            if (review && (_saved > 0 || _drafts.length > 1))
              TextButton(
                onPressed: _saving
                    ? null
                    : () async {
                        if (await _confirm(
                              '结束导入？',
                              '已保存的课程包会保留，未保存的课程将被放弃。',
                              '结束导入',
                            ) &&
                            context.mounted) {
                          Navigator.pop(context, _saved);
                        }
                      },
                child: const Text('结束'),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = review && box.maxWidth >= 720;
              const insets = EdgeInsets.fromLTRB(20, 16, 20, 24);
              final short = box.maxHeight < 260;
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1120 : 640),
                  child: Column(
                    children: [
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (wide)
                              Expanded(
                                flex: 4,
                                child: SingleChildScrollView(
                                  primary: false,
                                  padding: insets,
                                  child: _source(editable: false),
                                ),
                              ),
                            Expanded(
                              key: const ValueKey('activeCoursePanel'),
                              flex: 6,
                              child: SingleChildScrollView(
                                controller: _scroll,
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                padding: insets,
                                child: review
                                    ? _reviewPanel(wide: wide)
                                    : _source(editable: true),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          20,
                          short ? 0 : 8,
                          20,
                          short ? 0 : 14,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: box.maxHeight * (short ? .63 : .42),
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (_error != null)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Semantics(
                                      liveRegion: true,
                                      child: Text(
                                        _error!,
                                        style: TextStyle(
                                          color: c.danger,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ),
                                FilledButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : review
                                      ? _save
                                      : _canRead
                                      ? _recognize
                                      : null,
                                  icon: _busy && !_checkingName
                                      ? const SizedBox.square(
                                          dimension: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : Icon(
                                          review
                                              ? (needsEdit
                                                    ? Icons.edit_rounded
                                                    : Icons.check_rounded)
                                              : Icons.auto_awesome_rounded,
                                          size: 19,
                                        ),
                                  label: Text(
                                    _reading
                                        ? '正在识别课程…'
                                        : _picking
                                        ? '正在处理…'
                                        : _saving && !_checkingName
                                        ? '正在保存…'
                                        : review
                                        ? (needsEdit
                                              ? '补充缺失信息'
                                              : _drafts.length > 1
                                              ? '保存这节课'
                                              : '保存课程包')
                                        : '开始识别',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
