import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';
import '../storage.dart';

class StoryScreen extends StatefulWidget {
  final StorySession session;
  const StoryScreen({super.key, required this.session});

  @override
  State<StoryScreen> createState() => _StoryScreenState();
}

class _StoryScreenState extends State<StoryScreen> {
  late final StorySession s = widget.session;
  String _text = '';
  bool _writing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (s.story != null && s.story!.isNotEmpty) {
      _text = s.story!;
    } else {
      _write();
    }
  }

  Future<void> _write() async {
    setState(() {
      _writing = true;
      _error = null;
      _text = '';
    });
    final buf = StringBuffer();
    try {
      await for (final chunk in Api.writeStory(s)) {
        buf.write(chunk);
        if (!mounted) return;
        setState(() => _text = buf.toString());
      }
      s.story = buf.toString().trim();
      await Storage.save(s);
    } catch (e) {
      _error = '没写完：$e';
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lines = _text.split('\n');
    final title = lines.isNotEmpty ? lines.first.trim() : '';
    final body = lines.length > 1 ? lines.sublist(1) : <String>[];

    return Scaffold(
      appBar: AppBar(
        title: Text('${s.narrator}的故事'),
        actions: [
          if (!_writing && _text.isNotEmpty)
            IconButton(
              tooltip: '复制全文',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制', style: TextStyle(fontSize: 18))),
                );
              },
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
          children: [
            if (_text.isEmpty && _writing)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Column(
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 20),
                    Text('正在把您的故事写成书……', style: TextStyle(fontSize: 20, color: AppColors.inkSoft)),
                  ],
                ),
              ),
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 24),
                child: Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, height: 1.4)),
              ),
            for (final l in body) _line(l.trim()),
            if (_writing && _text.isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('还在写……', style: TextStyle(fontSize: 17, color: AppColors.inkSoft)),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(_error!, style: const TextStyle(fontSize: 17, color: Color(0xFFB3261E))),
              ),
            if (!_writing) ...[
              const SizedBox(height: 32),
              OutlinedButton.icon(
                onPressed: _write,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('重新写一遍'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _line(String l) {
    if (l.isEmpty) return const SizedBox(height: 6);
    if (l.startsWith('上篇') || l.startsWith('下篇')) {
      final isIf = l.startsWith('下篇');
      return Container(
        margin: const EdgeInsets.only(top: 28, bottom: 16),
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          border: Border.symmetric(horizontal: BorderSide(color: isIf ? AppColors.accent : AppColors.line, width: 1.5)),
        ),
        child: Text(
          l,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: isIf ? AppColors.accent : AppColors.ink),
        ),
      );
    }
    if (RegExp(r'^第[一二三四五六七八九十百\d]+章').hasMatch(l)) {
      return Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 10),
        child: Text(l, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text('　　$l', style: const TextStyle(fontSize: 20, height: 1.85)),
    );
  }
}
