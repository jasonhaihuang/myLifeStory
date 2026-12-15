import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../main.dart';
import '../models.dart';
import '../storage.dart';

/// 我讲过的话：每段录音和它的文字，可以回放、改字、一次替换所有同一个词
class RecordingsScreen extends StatefulWidget {
  final StorySession session;
  const RecordingsScreen({super.key, required this.session});

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  late final StorySession s = widget.session;
  final _player = AudioPlayer();
  ChatMessage? _playing;
  String? _playingPath;
  StreamSubscription<void>? _doneSub;

  @override
  void initState() {
    super.initState();
    _doneSub = _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playing = null;
          _playingPath = null;
        });
      }
    });
  }

  @override
  void dispose() {
    _doneSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _togglePlay(ChatMessage m) async {
    if (_playing == m) {
      await _player.stop();
      setState(() => _playing = null);
      return;
    }
    await _player.stop();
    setState(() {
      _playing = m;
      _playingPath = null;
    });
    await _player.play(DeviceFileSource(m.audioPath!));
  }

  Future<void> _togglePath(String p) async {
    await _player.stop();
    if (_playingPath == p) {
      setState(() => _playingPath = null);
      return;
    }
    setState(() {
      _playing = null;
      _playingPath = p;
    });
    await _player.play(DeviceFileSource(p));
  }

  Future<void> _edit(ChatMessage m) async {
    final result = await showDialog<String>(context: context, builder: (_) => _EditDialog(message: m));
    if (result == null) return;
    setState(() => m.text = result);
    await Storage.save(s);
  }

  Future<void> _replaceAll() async {
    final done = await showDialog<int>(context: context, builder: (_) => _ReplaceDialog(session: s));
    if (done == null || !mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已替换 $done 处', style: const TextStyle(fontSize: 18))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final answers = s.answers;
    final children = <Widget>[];
    Stage? cur;
    for (final m in answers) {
      if (m.stage != cur) {
        cur = m.stage;
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          child: Text(cur.label, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.accent)),
        ));
      }
      children.add(_RecordingCard(
        message: m,
        playing: _playing == m,
        onPlay: (m.audioPath != null && File(m.audioPath!).existsSync()) ? () => _togglePlay(m) : null,
        onEdit: () => _edit(m),
      ));
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('我讲过的话'),
        actions: [
          if (answers.isNotEmpty)
            TextButton.icon(
              onPressed: _replaceAll,
              icon: const Icon(Icons.find_replace_rounded),
              label: const Text('替换词语', style: TextStyle(fontSize: 17)),
            ),
        ],
      ),
      body: SafeArea(
        child: answers.isEmpty && s.unheardAudio.isEmpty
            ? const Center(child: Text('还没有录音', style: TextStyle(fontSize: 20, color: AppColors.inkSoft)))
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      '点文字可以改错字。名字、地名认错了，用右上角“替换词语”一次改完。',
                      style: TextStyle(fontSize: 16, color: AppColors.inkSoft, height: 1.5),
                    ),
                  ),
                  ...children,
                  if (s.unheardAudio.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 24, 4, 8),
                      child: Text('没识别出文字的录音',
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.inkSoft)),
                    ),
                    for (final p in s.unheardAudio)
                      if (File(p).existsSync())
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: IconButton(
                            iconSize: 36,
                            color: AppColors.accent,
                            icon: Icon(_playingPath == p ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded),
                            onPressed: () => _togglePath(p),
                          ),
                          title: const Text('录音（没有文字）', style: TextStyle(fontSize: 18)),
                        ),
                  ],
                ],
              ),
      ),
    );
  }
}

class _RecordingCard extends StatelessWidget {
  final ChatMessage message;
  final bool playing;
  final VoidCallback? onPlay;
  final VoidCallback onEdit;
  const _RecordingCard({required this.message, required this.playing, required this.onPlay, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final t = message.time;
    final when = '${t.month}月${t.day}日 ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final d = Duration(milliseconds: message.durationMs);
    final len = message.durationMs > 0 ? ' · ${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}' : '';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: playing ? AppColors.accent : AppColors.line, width: playing ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: onPlay,
                    iconSize: 36,
                    color: AppColors.accent,
                    tooltip: playing ? '停止' : '听录音',
                    icon: Icon(onPlay == null
                        ? Icons.keyboard_rounded
                        : (playing ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded)),
                  ),
                  Text('$when$len', style: const TextStyle(fontSize: 16, color: AppColors.inkSoft)),
                  const Spacer(),
                  if (message.edited)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: AppColors.bubbleMe, borderRadius: BorderRadius.circular(8)),
                      child: const Text('改过', style: TextStyle(fontSize: 14)),
                    ),
                  const SizedBox(width: 4),
                  const Icon(Icons.edit_outlined, size: 20, color: AppColors.inkSoft),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(message.text, style: const TextStyle(fontSize: 20, height: 1.6)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditDialog extends StatefulWidget {
  final ChatMessage message;
  const _EditDialog({required this.message});

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _ctrl = TextEditingController(text: widget.message.text);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orig = widget.message.originalText;
    return AlertDialog(
      title: const Text('改一改这段话'),
      content: SizedBox(
        width: double.maxFinite,
        child: TextField(
          controller: _ctrl,
          autofocus: true,
          minLines: 4,
          maxLines: 12,
          style: const TextStyle(fontSize: 19, height: 1.5),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
      ),
      actions: [
        if (orig != null && orig != _ctrl.text)
          TextButton(
            onPressed: () => setState(() => _ctrl.text = orig),
            child: const Text('恢复原文', style: TextStyle(fontSize: 17)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消', style: TextStyle(fontSize: 17))),
        FilledButton(
          onPressed: () {
            final v = _ctrl.text.trim();
            Navigator.pop(context, v.isEmpty ? null : v);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ReplaceDialog extends StatefulWidget {
  final StorySession session;
  const _ReplaceDialog({required this.session});

  @override
  State<_ReplaceDialog> createState() => _ReplaceDialogState();
}

class _ReplaceDialogState extends State<_ReplaceDialog> {
  final _from = TextEditingController();
  final _to = TextEditingController();
  bool _alsoStories = true;

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  int _count(String text, String word) => word.isEmpty ? 0 : word.allMatches(text).length;

  int get _inAnswers => widget.session.answers.fold(0, (n, m) => n + _count(m.text, _from.text));
  int get _inStories => widget.session.versions.fold(0, (n, v) => n + _count(v.text, _from.text));

  Future<void> _apply() async {
    final from = _from.text, to = _to.text;
    var n = 0;
    for (final m in widget.session.answers) {
      final c = _count(m.text, from);
      if (c > 0) {
        m.text = m.text.replaceAll(from, to);
        n += c;
      }
    }
    if (_alsoStories) {
      for (final v in widget.session.versions) {
        final c = _count(v.text, from);
        if (c > 0) {
          v.text = v.text.replaceAll(from, to);
          n += c;
        }
      }
    }
    await Storage.save(widget.session);
    if (mounted) Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) {
    final a = _inAnswers, st = _inStories;
    final total = a + (_alsoStories ? st : 0);
    return AlertDialog(
      title: const Text('替换词语'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _from,
            autofocus: true,
            style: const TextStyle(fontSize: 19),
            decoration: const InputDecoration(labelText: '认错的词', hintText: '比如：王建过'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _to,
            style: const TextStyle(fontSize: 19),
            decoration: const InputDecoration(labelText: '改成', hintText: '比如：王建国'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 14),
          if (_from.text.isNotEmpty)
            Text('讲过的话里有 $a 处', style: const TextStyle(fontSize: 17)),
          if (widget.session.versions.isNotEmpty)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _alsoStories,
              onChanged: (v) => setState(() => _alsoStories = v ?? true),
              title: Text(
                _from.text.isEmpty ? '同时改已写好的故事稿' : '同时改已写好的故事稿（$st 处）',
                style: const TextStyle(fontSize: 17),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消', style: TextStyle(fontSize: 17))),
        FilledButton(
          onPressed: total > 0 && _from.text != _to.text ? _apply : null,
          child: Text(total > 0 ? '全部替换（$total 处）' : '全部替换'),
        ),
      ],
    );
  }
}
