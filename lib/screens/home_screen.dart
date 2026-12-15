import 'package:flutter/material.dart';

import '../main.dart';
import '../models.dart';
import '../storage.dart';
import 'interview_screen.dart';
import 'settings_screen.dart';
import 'story_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<StorySession> _sessions = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await Storage.loadAll();
    if (!mounted) return;
    setState(() {
      _sessions = list;
      _loading = false;
    });
  }

  Future<void> _startNew() async {
    final name = await showDialog<String>(context: context, builder: (_) => const _NameDialog());
    if (name == null || !mounted) return;
    final s = StorySession(id: DateTime.now().millisecondsSinceEpoch.toString(), narrator: name);
    await Storage.save(s);
    await _open(s);
  }

  Future<void> _open(StorySession s) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => InterviewScreen(session: s)));
    _reload();
  }

  Future<void> _openStory(StorySession s) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => StoryScreen(session: s)));
    _reload();
  }

  Future<void> _confirmDelete(StorySession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这本故事？'),
        content: Text('「${s.narrator}」的所有录音、原话和故事都会删除，不能恢复。录音和原话是最珍贵的，请想清楚。', style: const TextStyle(fontSize: 18)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('不删', style: TextStyle(fontSize: 18))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
    if (ok == true) {
      await Storage.delete(s.id);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 32, 20, 32),
                children: [
                  Row(
                    children: [
                      const Expanded(child: Text('人生故事', style: TextStyle(fontSize: 34, fontWeight: FontWeight.w700))),
                      IconButton(
                        tooltip: '声音设置',
                        iconSize: 30,
                        icon: const Icon(Icons.settings_outlined),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '陪您慢慢聊一生，写成一本书。\n上篇是真实走过的路，下篇是那年没走的路。',
                    style: TextStyle(fontSize: 19, height: 1.6, color: AppColors.inkSoft),
                  ),
                  const SizedBox(height: 28),
                  FilledButton.icon(
                    onPressed: _startNew,
                    icon: const Icon(Icons.mic_rounded, size: 28),
                    label: const Text('开始一本新的故事'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(68)),
                  ),
                  const SizedBox(height: 32),
                  if (_sessions.isNotEmpty)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('我的故事', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                    ),
                  for (final s in _sessions) _SessionCard(
                    session: s,
                    onContinue: () => _open(s),
                    onStory: s.versions.isEmpty ? null : () => _openStory(s),
                    onDelete: () => _confirmDelete(s),
                  ),
                ],
              ),
      ),
    );
  }
}

class _SessionCard extends StatelessWidget {
  final StorySession session;
  final VoidCallback onContinue;
  final VoidCallback? onStory;
  final VoidCallback onDelete;

  const _SessionCard({required this.session, required this.onContinue, required this.onStory, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final progress = session.interviewDone ? '采访已完成' : '聊到：${session.stage.label}';
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${session.narrator}的故事', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              ),
              IconButton(onPressed: onDelete, icon: const Icon(Icons.delete_outline), tooltip: '删除'),
            ],
          ),
          Text('$progress · 已讲了 ${session.userAnswers} 段', style: const TextStyle(fontSize: 17, color: AppColors.inkSoft)),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: OutlinedButton(onPressed: onContinue, child: const Text('接着聊'))),
              if (onStory != null) ...[
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: onStory, child: const Text('看故事'))),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctrl.text.trim();
    Navigator.pop(context, v.isEmpty ? '我' : v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('这是谁的故事？'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        style: const TextStyle(fontSize: 20),
        decoration: const InputDecoration(hintText: '比如：爸爸、王阿姨、我自己'),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消', style: TextStyle(fontSize: 18))),
        FilledButton(onPressed: _submit, child: const Text('开始')),
      ],
    );
  }
}
