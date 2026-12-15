import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';
import '../services/live_recorder.dart';
import '../services/speaker.dart';
import '../storage.dart';
import 'recordings_screen.dart';
import 'settings_screen.dart';
import 'story_screen.dart';

class InterviewScreen extends StatefulWidget {
  final StorySession session;
  const InterviewScreen({super.key, required this.session});

  @override
  State<InterviewScreen> createState() => _InterviewScreenState();
}

class _InterviewScreenState extends State<InterviewScreen> {
  late final StorySession s = widget.session;
  final _rec = LiveRecorder();
  final _speaker = Speaker.instance;
  final _scroll = ScrollController();
  final _textCtrl = TextEditingController();

  bool _recording = false;
  bool _finishing = false; // 停止后等最后几个字 / 后备转写
  bool _thinking = false;
  bool _typing = false;
  String? _streaming; // 正在生成中的那句话
  String? _error;
  Duration _recElapsed = Duration.zero;
  Timer? _recTimer;

  // 去掉开头的 [[NEXT]] / [[DONE]] 标记（流式时可能只到一半，比如 "[[NE"）
  static final _marker = RegExp(r'^\s*\[\[?(N(E(XT?)?)?|D(O(NE?)?)?)?\]?\]?');
  static final _sentenceEnd = RegExp(r'[。！？!?；…]');

  bool get _busy => _finishing || _thinking;

  @override
  void initState() {
    super.initState();
    _speaker.init();
    _rec.finalText.addListener(_scrollToEnd);
    _rec.partialText.addListener(_scrollToEnd);
    if (s.messages.isEmpty) {
      _ask();
    } else if (s.pendingAudio != null) {
      _error = '上次有一段录音还没整理成文字，可以点“重试”。';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd(jump: true));
  }

  @override
  void dispose() {
    _recTimer?.cancel();
    _rec.dispose();
    _speaker.stop();
    _scroll.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  // ---------------- 采访者提问（流式，边出字边朗读） ----------------
  Future<void> _ask() async {
    setState(() {
      _thinking = true;
      _streaming = '';
      _error = null;
    });
    final buf = StringBuffer();
    var spokenUpTo = 0;
    try {
      await for (final chunk in Api.nextQuestion(s)) {
        buf.write(chunk);
        final shown = _clean(buf.toString());
        final m = _sentenceEnd.allMatches(shown).where((m) => m.end > spokenUpTo).toList();
        if (m.isNotEmpty) {
          _speaker.say(shown.substring(spokenUpTo, m.last.end));
          spokenUpTo = m.last.end;
        }
        if (!mounted) return;
        setState(() => _streaming = shown);
        _scrollToEnd();
      }
      final raw = buf.toString().trimLeft();
      final advance = raw.startsWith('[[NEXT]]');
      final done = raw.startsWith('[[DONE]]');
      final text = _clean(raw).trimRight();
      if (spokenUpTo < text.length) _speaker.say(text.substring(spokenUpTo));
      if (advance && !s.stage.isLast) s.stage = s.stage.next;
      if (done) s.interviewDone = true;
      if (text.isNotEmpty) s.messages.add(ChatMessage(role: 'assistant', text: text, stage: s.stage));
      await Storage.save(s);
    } catch (e) {
      _error = '网络不太好，没拿到下一个问题：$e';
    } finally {
      if (mounted) {
        setState(() {
          _thinking = false;
          _streaming = null;
        });
        _scrollToEnd();
      }
    }
  }

  String _clean(String raw) => raw.replaceFirst(_marker, '').trimLeft();

  // ---------------- 录音 ----------------
  Future<void> _toggleRecord() async {
    if (_recording) return _stopRecord();
    await _speaker.stop();
    if (!await _rec.hasPermission()) {
      _toast('需要麦克风权限才能录音，请在手机设置里允许。');
      return;
    }
    await _rec.start();
    _recElapsed = Duration.zero;
    _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recElapsed += const Duration(seconds: 1));
    });
    setState(() {
      _recording = true;
      _error = null;
    });
    _scrollToEnd();
  }

  Future<void> _stopRecord() async {
    _recTimer?.cancel();
    setState(() {
      _recording = false;
      _finishing = true;
    });
    try {
      final r = await _rec.stop();
      if (r.durationMs < 800) {
        _toast('时间太短了。按一下开始说，说完再按一下。');
        File(r.path).delete().ignore();
        return;
      }
      if (r.text.isNotEmpty) {
        await _addAnswer(r.text, audioPath: r.path, durationMs: r.durationMs);
        return;
      }
      if (r.liveOk) {
        // 实时转写正常但没识别出字：录音照样保留（原始资料不删），放在“我讲过的话”里
        s.unheardAudio.add(r.path);
        await Storage.save(s);
        _toast('没听清，麻烦再说一遍。刚才的录音已保存。');
        return;
      }
      await _transcribeFile(r.path, r.durationMs);
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  /// 后备：把整段录音传上去转写
  Future<void> _transcribeFile(String path, int durationMs) async {
    s.pendingAudio = path;
    s.pendingDurationMs = durationMs;
    await Storage.save(s);
    if (mounted) setState(() => _finishing = true);
    try {
      final text = await Api.transcribe(path);
      s.pendingAudio = null;
      await Storage.save(s);
      if (text.isEmpty) {
        s.unheardAudio.add(path);
        await Storage.save(s);
        _toast('没听清，麻烦再说一遍。刚才的录音已保存。');
      } else {
        await _addAnswer(text, audioPath: path, durationMs: durationMs);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '这段话还没整理成文字（$e），录音保存着，可以点“重试”。');
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  Future<void> _addAnswer(String text, {String? audioPath, int durationMs = 0}) async {
    s.messages.add(ChatMessage(
      role: 'user',
      text: text,
      originalText: text, // 原话单独留底，之后怎么改都能恢复
      stage: s.stage,
      audioPath: audioPath,
      durationMs: durationMs,
    ));
    await Storage.save(s);
    if (!mounted) return;
    setState(() {});
    _scrollToEnd();
    await _ask();
  }

  Future<void> _sendTyped() async {
    final t = _textCtrl.text.trim();
    if (t.isEmpty || _busy) return;
    _textCtrl.clear();
    await _speaker.stop();
    await _addAnswer(t);
  }

  Future<void> _retry() async {
    final p = s.pendingAudio;
    if (p != null && File(p).existsSync()) {
      await _transcribeFile(p, s.pendingDurationMs);
    } else {
      s.pendingAudio = null;
      await _ask();
    }
  }

  Future<void> _nextStage() async {
    if (s.stage.isLast || _busy) return;
    await _speaker.stop();
    s.stage = s.stage.next;
    await Storage.save(s);
    await _ask();
  }

  Future<void> _open(Widget page) async {
    await _speaker.stop();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (mounted) setState(() {});
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg, style: const TextStyle(fontSize: 18))));
  }

  void _scrollToEnd({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position.maxScrollExtent;
      if (jump) {
        _scroll.jumpTo(pos);
      } else {
        _scroll.animateTo(pos, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  // ---------------- 界面 ----------------
  @override
  Widget build(BuildContext context) {
    final canWrite = s.userAnswers >= 3;
    final locked = _busy || _recording;
    return Scaffold(
      appBar: AppBar(
        title: Text('${s.narrator}的故事'),
        actions: [
          IconButton(
            tooltip: '我讲过的话',
            icon: const Icon(Icons.library_music_outlined),
            onPressed: locked ? null : () => _open(RecordingsScreen(session: s)),
          ),
          IconButton(
            tooltip: '声音设置',
            icon: Icon(_speaker.enabled ? Icons.record_voice_over_rounded : Icons.voice_over_off_rounded),
            onPressed: locked ? null : () => _open(const SettingsScreen()),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _StageBar(current: s.stage, done: s.interviewDone),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                children: [
                  for (final m in s.messages) _Bubble(text: m.text, isUser: m.isUser),
                  if (_streaming != null) _Bubble(text: _streaming!.isEmpty ? '……' : _streaming!, isUser: false),
                  if (_recording || _finishing) _LiveBubble(rec: _rec, finishing: _finishing),
                ],
              ),
            ),
            if (_error != null) _ErrorBar(message: _error!, onRetry: _busy ? null : _retry),
            if (canWrite)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: s.interviewDone
                      ? FilledButton.icon(
                          onPressed: locked ? null : () => _open(StoryScreen(session: s)),
                          icon: const Icon(Icons.auto_stories_rounded),
                          label: const Text('写成故事'),
                        )
                      : OutlinedButton.icon(
                          onPressed: locked ? null : () => _open(StoryScreen(session: s)),
                          icon: const Icon(Icons.auto_stories_outlined),
                          label: Text(s.versions.isEmpty ? '先写成故事看看' : '看故事'),
                        ),
                ),
              ),
            _typing ? _typingBar() : _micBar(),
          ],
        ),
      ),
    );
  }

  Widget _micBar() {
    final mmss = '${_recElapsed.inMinutes}:${(_recElapsed.inSeconds % 60).toString().padLeft(2, '0')}';
    final label = _recording
        ? '正在听 $mmss，说完再按一下'
        : _finishing
            ? '正在整理您的话……'
            : _thinking
                ? '正在想下一个问题……'
                : '按一下开始说';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _SideButton(
                icon: Icons.keyboard_rounded,
                label: '打字',
                onTap: _recording ? null : () => setState(() => _typing = true),
              ),
              _MicButton(rec: _rec, recording: _recording, busy: _busy, onTap: _busy ? null : _toggleRecord),
              _SideButton(
                icon: Icons.skip_next_rounded,
                label: '聊下一段',
                onTap: (s.stage.isLast || _busy || _recording) ? null : _nextStage,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(fontSize: 18, color: AppColors.inkSoft)),
        ],
      ),
    );
  }

  Widget _typingBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
      child: Row(
        children: [
          IconButton(onPressed: () => setState(() => _typing = false), icon: const Icon(Icons.mic_rounded, size: 30)),
          Expanded(
            child: TextField(
              controller: _textCtrl,
              minLines: 1,
              maxLines: 4,
              style: const TextStyle(fontSize: 20),
              decoration: InputDecoration(
                hintText: '写下您想说的……',
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: AppColors.line),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _busy ? null : _sendTyped, child: const Text('发送')),
        ],
      ),
    );
  }
}

/// 录音时实时显示的文字：确定的字深色，还在识别的字浅色
class _LiveBubble extends StatelessWidget {
  final LiveRecorder rec;
  final bool finishing;
  const _LiveBubble({required this.rec, required this.finishing});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([rec.finalText, rec.partialText, rec.liveError]),
      builder: (context, _) {
        final fin = rec.finalText.value;
        final part = rec.partialText.value;
        final err = rec.liveError.value;
        final empty = fin.isEmpty && part.isEmpty;
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.bubbleMe.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.accent.withValues(alpha: 0.4), width: 1.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (empty)
                  Text(
                    err ?? (finishing ? '正在整理……' : '在听，您慢慢说……'),
                    style: const TextStyle(fontSize: 18, color: AppColors.inkSoft),
                  )
                else
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: fin, style: const TextStyle(color: AppColors.ink)),
                      TextSpan(text: part, style: const TextStyle(color: AppColors.inkSoft)),
                    ]),
                    style: const TextStyle(fontSize: 20, height: 1.55),
                  ),
                if (!empty && err != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(err, style: const TextStyle(fontSize: 15, color: AppColors.inkSoft)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 麦克风按钮：录音时外圈随声音大小跳动
class _MicButton extends StatelessWidget {
  final LiveRecorder rec;
  final bool recording;
  final bool busy;
  final VoidCallback? onTap;
  const _MicButton({required this.rec, required this.recording, required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    const red = Color(0xFFD9442B);
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 140,
        height: 140,
        child: ValueListenableBuilder<double>(
          valueListenable: rec.level,
          builder: (context, level, _) {
            final ring = recording ? 100 + 38 * level : 100.0;
            return Stack(
              alignment: Alignment.center,
              children: [
                if (recording)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 90),
                    width: ring,
                    height: ring,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: red.withValues(alpha: 0.18)),
                  ),
                Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: busy ? AppColors.line : (recording ? red : AppColors.accent),
                  ),
                  child: busy
                      ? const Padding(
                          padding: EdgeInsets.all(34),
                          child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white),
                        )
                      : Icon(recording ? Icons.stop_rounded : Icons.mic_rounded, color: Colors.white, size: 52),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StageBar extends StatelessWidget {
  final Stage current;
  final bool done;
  const _StageBar({required this.current, required this.done});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final st in Stage.values)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: st == current && !done
                      ? AppColors.accent
                      : (st.index < current.index || done ? AppColors.bubbleMe : Colors.transparent),
                  border: Border.all(color: st == current && !done ? AppColors.accent : AppColors.line),
                ),
                child: Text(
                  st.label,
                  style: TextStyle(fontSize: 16, color: st == current && !done ? Colors.white : AppColors.ink),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final String text;
  final bool isUser;
  const _Bubble({required this.text, required this.isUser});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isUser ? AppColors.bubbleMe : AppColors.bubbleAi,
          borderRadius: BorderRadius.circular(18),
          border: isUser ? null : Border.all(color: AppColors.line),
        ),
        child: Text(text, style: const TextStyle(fontSize: 20, height: 1.55, color: AppColors.ink)),
      ),
    );
  }
}

class _SideButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _SideButton({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = onTap == null ? AppColors.line : AppColors.ink;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        width: 84,
        height: 84,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 32, color: color),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 15, color: color)),
          ],
        ),
      ),
    );
  }
}

class _ErrorBar extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const _ErrorBar({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(color: const Color(0xFFFBE9E4), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Expanded(child: Text(message, style: const TextStyle(fontSize: 16))),
          TextButton(onPressed: onRetry, child: const Text('重试', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
  }
}
