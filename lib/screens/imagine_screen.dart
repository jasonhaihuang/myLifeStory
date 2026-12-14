import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';

/// 加入想象之前，先和编辑商量：想怎么改、从哪里分岔、哪些不能动
/// 返回商量记录，故事页按它来写
class ImagineScreen extends StatefulWidget {
  final StorySession session;
  const ImagineScreen({super.key, required this.session});

  @override
  State<ImagineScreen> createState() => _ImagineScreenState();
}

class _ImagineScreenState extends State<ImagineScreen> {
  final _plan = <ChatMessage>[];
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  String? _streaming;
  String? _error;

  bool get _thinking => _streaming != null;
  bool get _canWrite => _plan.any((m) => m.isUser) && !_thinking;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    setState(() {
      _streaming = '';
      _error = null;
    });
    final buf = StringBuffer();
    try {
      await for (final chunk in Api.plan(widget.session, _plan)) {
        buf.write(chunk);
        if (!mounted) return;
        setState(() => _streaming = buf.toString());
        _toEnd();
      }
      final t = buf.toString().trim();
      if (t.isNotEmpty) _plan.add(ChatMessage(role: 'assistant', text: t, stage: Stage.crossroads));
    } catch (e) {
      _error = '网络不太好：$e';
    } finally {
      if (mounted) setState(() => _streaming = null);
      _toEnd();
    }
  }

  Future<void> _send() async {
    final t = _ctrl.text.trim();
    if (t.isEmpty || _thinking) return;
    _ctrl.clear();
    setState(() => _plan.add(ChatMessage(role: 'user', text: t, stage: Stage.crossroads)));
    _toEnd();
    await _ask();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('想怎么改写？')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.all(16),
                children: [
                  const Text(
                    '先商量好再写。您可以选一个方向，也可以说说自己的想法，比如“如果那年去考了大学”。真实的部分会照原意保留。',
                    style: TextStyle(fontSize: 16, color: AppColors.inkSoft, height: 1.5),
                  ),
                  const SizedBox(height: 8),
                  for (final m in _plan) _bubble(m.text, m.isUser),
                  if (_streaming != null) _bubble(_streaming!.isEmpty ? '……' : _streaming!, false),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(children: [
                        Expanded(child: Text(_error!, style: const TextStyle(fontSize: 16, color: Color(0xFFB3261E)))),
                        TextButton(onPressed: _ask, child: const Text('重试', style: TextStyle(fontSize: 17))),
                      ]),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _canWrite ? () => Navigator.pop(context, List<ChatMessage>.from(_plan)) : null,
                  icon: const Icon(Icons.edit_note_rounded),
                  label: const Text('按这个写'),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      minLines: 1,
                      maxLines: 4,
                      style: const TextStyle(fontSize: 19),
                      decoration: InputDecoration(
                        hintText: '比如：选第一个，结局要和老伴在一起',
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: AppColors.line),
                        ),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _thinking ? null : _send, child: const Text('发送')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bubble(String text, bool isUser) => Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.86),
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: isUser ? AppColors.bubbleMe : Colors.white,
            borderRadius: BorderRadius.circular(18),
            border: isUser ? null : Border.all(color: AppColors.line),
          ),
          child: Text(text, style: const TextStyle(fontSize: 19, height: 1.55)),
        ),
      );
}
