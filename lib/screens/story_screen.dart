import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';
import '../storage.dart';
import 'imagine_screen.dart';

/// 故事：原稿（讲述人自己的话）+ 每一次润色 / 改写的版本，全部保存，可以来回看
class StoryScreen extends StatefulWidget {
  final StorySession session;
  const StoryScreen({super.key, required this.session});

  @override
  State<StoryScreen> createState() => _StoryScreenState();
}

class _StoryScreenState extends State<StoryScreen> {
  late final StorySession s = widget.session;
  StoryVersion? _selected; // null = 原稿
  StoryVersion? _draft; // 正在写的版本
  String? _error;

  bool get _writing => _draft != null;

  @override
  void initState() {
    super.initState();
    if (s.versions.isEmpty) {
      // 默认先按原意润色一版
      WidgetsBinding.instance.addPostFrameCallback((_) => _write(StoryKind.polish));
    } else {
      _selected = s.versions.last;
    }
  }

  Future<void> _write(StoryKind kind, {List<ChatMessage> plan = const []}) async {
    final v = StoryVersion(id: DateTime.now().millisecondsSinceEpoch.toString(), kind: kind, text: '', plan: plan);
    setState(() {
      _draft = v;
      _selected = v;
      _error = null;
    });
    final buf = StringBuffer();
    try {
      await for (final chunk in Api.writeStory(s, kind, plan: plan)) {
        buf.write(chunk);
        if (!mounted) return;
        setState(() => v.text = buf.toString());
      }
      v.text = buf.toString().trim();
      if (v.text.isNotEmpty) {
        s.versions.add(v);
        await Storage.save(s);
      }
    } catch (e) {
      _error = '没写完：$e';
    } finally {
      if (mounted) {
        setState(() {
          _draft = null;
          if (!s.versions.contains(v)) _selected = s.versions.isEmpty ? null : s.versions.last;
        });
      }
    }
  }

  Future<void> _imagine() async {
    final plan = await Navigator.of(context).push<List<ChatMessage>>(
      MaterialPageRoute(builder: (_) => ImagineScreen(session: s)),
    );
    if (plan != null && plan.isNotEmpty && mounted) await _write(StoryKind.imagine, plan: plan);
  }

  Future<void> _delete(StoryVersion v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这一版？'),
        content: const Text('删除后不能恢复。原稿和其他版本不受影响。', style: TextStyle(fontSize: 18)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('不删', style: TextStyle(fontSize: 18))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
    if (ok != true) return;
    s.versions.remove(v);
    await Storage.save(s);
    setState(() => _selected = s.versions.isEmpty ? null : s.versions.last);
  }

  String _oralText() {
    final b = StringBuffer();
    Stage? cur;
    for (final m in s.answers) {
      if (m.stage != cur) {
        cur = m.stage;
        b.writeln('\n【${cur.label}】');
      }
      b.writeln(m.text);
    }
    return b.toString().trim();
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    final text = sel == null ? _oralText() : sel.text;
    return Scaffold(
      appBar: AppBar(
        title: Text('${s.narrator}的故事'),
        actions: [
          if (!_writing && text.isNotEmpty)
            IconButton(
              tooltip: '复制全文',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('已复制', style: TextStyle(fontSize: 18))));
              },
            ),
          if (!_writing && sel != null)
            IconButton(tooltip: '删除这一版', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(sel)),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _VersionBar(
              versions: [...s.versions, if (_draft != null) _draft!],
              selected: sel,
              writing: _draft,
              onSelect: _writing ? null : (v) => setState(() => _selected = v),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                children: [
                  _Explainer(version: sel),
                  if (sel == null)
                    ..._oral()
                  else ...[
                    if (sel.text.isEmpty && _writing)
                      const Padding(
                        padding: EdgeInsets.only(top: 60),
                        child: Column(children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 20),
                          Text('正在写……', style: TextStyle(fontSize: 20, color: AppColors.inkSoft)),
                        ]),
                      ),
                    ..._rendered(sel.text),
                    if (sel.kind == StoryKind.imagine && sel.plan.isNotEmpty && !_writing) _PlanRecord(plan: sel.plan),
                  ],
                  if (_writing && (sel?.text.isNotEmpty ?? false))
                    const Text('还在写……', style: TextStyle(fontSize: 17, color: AppColors.inkSoft)),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(_error!, style: const TextStyle(fontSize: 17, color: Color(0xFFB3261E))),
                    ),
                ],
              ),
            ),
            if (!_writing)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _write(StoryKind.polish),
                        child: const Text('按原意润色'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: _imagine,
                        child: const Text('加入想象…'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _oral() {
    final out = <Widget>[];
    Stage? cur;
    for (final m in s.answers) {
      if (m.stage != cur) {
        cur = m.stage;
        out.add(Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 10),
          child: Text(cur.label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
        ));
      }
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(m.text, style: const TextStyle(fontSize: 20, height: 1.8)),
      ));
    }
    if (out.isEmpty) {
      out.add(const Text('还没有讲过的话。', style: TextStyle(fontSize: 20, color: AppColors.inkSoft)));
    }
    return out;
  }

  List<Widget> _rendered(String text) {
    final lines = text.split('\n');
    final out = <Widget>[];
    var first = true;
    for (final raw in lines) {
      final l = raw.trim();
      if (l.isEmpty) {
        out.add(const SizedBox(height: 6));
        continue;
      }
      if (first) {
        first = false;
        out.add(Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 20),
          child: Text(l,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, height: 1.4)),
        ));
      } else if (l.startsWith('上篇') || l.startsWith('下篇')) {
        final isIf = l.startsWith('下篇');
        out.add(Container(
          margin: const EdgeInsets.only(top: 24, bottom: 14),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: Border.symmetric(
                horizontal: BorderSide(color: isIf ? AppColors.accent : AppColors.line, width: 1.5)),
          ),
          child: Text(l,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 24, fontWeight: FontWeight.w700, color: isIf ? AppColors.accent : AppColors.ink)),
        ));
      } else if (RegExp(r'^第[一二三四五六七八九十百\d]+章').hasMatch(l)) {
        out.add(Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 10),
          child: Text(l, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
        ));
      } else {
        out.add(Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text('　　$l', style: const TextStyle(fontSize: 20, height: 1.85)),
        ));
      }
    }
    return out;
  }
}

class _VersionBar extends StatelessWidget {
  final List<StoryVersion> versions;
  final StoryVersion? selected;
  final StoryVersion? writing;
  final ValueChanged<StoryVersion?>? onSelect;
  const _VersionBar({required this.versions, required this.selected, required this.writing, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    String label(StoryVersion v) {
      if (v == writing) return '${v.kind.label} · 写作中';
      final t = v.createdAt;
      return '${v.kind.label} · ${t.month}/${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    Widget chip(String text, bool on, VoidCallback? tap) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: tap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: on ? AppColors.accent : Colors.transparent,
                border: Border.all(color: on ? AppColors.accent : AppColors.line),
              ),
              child: Text(text, style: TextStyle(fontSize: 16, color: on ? Colors.white : AppColors.ink)),
            ),
          ),
        );

    return SizedBox(
      height: 50,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          chip('原稿', selected == null, onSelect == null ? null : () => onSelect!(null)),
          for (final v in versions.reversed) chip(label(v), selected == v, onSelect == null ? null : () => onSelect!(v)),
        ],
      ),
    );
  }
}

class _Explainer extends StatelessWidget {
  final StoryVersion? version;
  const _Explainer({required this.version});

  @override
  Widget build(BuildContext context) {
    final text = switch (version?.kind) {
      null => '这是您亲口讲的话，原样保存。认错的字可以到“我讲过的话”里改。',
      StoryKind.polish => '按原意润色：只理顺语句、排好顺序，不添加您没讲过的事。',
      StoryKind.imagine => '加入想象：按您商量好的方向改写，其余部分忠于原稿。',
      StoryKind.legacy => '第一版 App 写的稿子，保留着供参考。',
    };
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppColors.bubbleMe.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(12)),
      child: Text(text, style: const TextStyle(fontSize: 16, height: 1.5, color: AppColors.inkSoft)),
    );
  }
}

class _PlanRecord extends StatelessWidget {
  final List<ChatMessage> plan;
  const _PlanRecord({required this.plan});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('当时是怎么商量的', style: TextStyle(fontSize: 18, color: AppColors.inkSoft)),
        children: [
          for (final m in plan)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text('${m.isUser ? '我' : '编辑'}：${m.text}', style: const TextStyle(fontSize: 17, height: 1.5)),
            ),
        ],
      ),
    );
  }
}
