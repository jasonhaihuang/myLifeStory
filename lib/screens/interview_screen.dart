import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';
import '../storage.dart';
import 'story_screen.dart';

class InterviewScreen extends StatefulWidget {
  final StorySession session;
  const InterviewScreen({super.key, required this.session});

  @override
  State<InterviewScreen> createState() => _InterviewScreenState();
}

class _InterviewScreenState extends State<InterviewScreen> {
  late final StorySession s = widget.session;
  final _recorder = AudioRecorder();
  final _tts = FlutterTts();
  final _scroll = ScrollController();
  final _textCtrl = TextEditingController();

  bool _recording = false;
  bool _transcribing = false;
  bool _thinking = false;
  bool _typing = false;
  bool _ttsOn = true;
  String? _streaming; // 正在生成中的那句话
  String? _error;
  Duration _recElapsed = Duration.zero;
  Timer? _recTimer;

  // 边生成边朗读：每出一整句就读一句
  final List<String> _speechQueue = [];
  bool _speaking = false;

  // 去掉开头的 [[NEXT]] / [[DONE]] 标记（流式时可能只到一半，比如 "[[NE"）
  static final _marker = RegExp(r'^\s*\[\[?(N(E(XT?)?)?|D(O(NE?)?)?)?\]?\]?');
  static final _sentenceEnd = RegExp(r'[。！？!?；…]');

  bool get _busy => _transcribing || _thinking;

  @override
  void initState() {
    super.initState();
    _initTts();
    if (s.messages.isEmpty) {
      _ask();
    } else if (s.pendingAudio != null) {
      _error = '上次有一段录音还没整理好，可以点“重试”。';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd(jump: true));
  }

  Future<void> _initTts() async {
    await _tts.setLanguage('zh-CN');
    await _tts.setSpeechRate(0.5);
    await _tts.awaitSpeakCompletion(true);
  }

  @override
  void dispose() {
    _recTimer?.cancel();
    _recorder.dispose();
    _tts.stop();
    _scroll.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  // ---------------- 采访者提问（流式） ----------------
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
        // 读出已经完整的句子
        final m = _sentenceEnd.allMatches(shown).where((m) => m.end > spokenUpTo).toList();
        if (m.isNotEmpty) {
          _say(shown.substring(spokenUpTo, m.last.end));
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
      if (spokenUpTo < text.length) _say(text.substring(spokenUpTo));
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

  void _say(String text) {
    if (!_ttsOn || text.trim().isEmpty) return;
    _speechQueue.add(text.trim());
    _drainSpeech();
  }

  Future<void> _drainSpeech() async {
    if (_speaking) return;
    _speaking = true;
    while (_speechQueue.isNotEmpty && mounted) {
      await _tts.speak(_speechQueue.removeAt(0));
    }
    _speaking = false;
  }

  Future<void> _stopSpeech() async {
    _speechQueue.clear();
    await _tts.stop();
  }

  // ---------------- 录音 ----------------
  Future<void> _toggleRecord() async {
    if (_recording) {
      _recTimer?.cancel();
      final path = await _recorder.stop();
      setState(() => _recording = false);
      if (path != null) {
        if (_recElapsed.inMilliseconds < 800) {
          _toast('时间太短了，按一下开始，说完再按一下。');
          File(path).delete().ignore();
        } else {
          await _handleAudio(path);
        }
      }
      return;
    }
    await _stopSpeech();
    if (!await _recorder.hasPermission()) {
      _toast('需要麦克风权限才能录音，请在手机设置里允许。');
      return;
    }
    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 16000, numChannels: 1, bitRate: 64000),
      path: path,
    );
    _recElapsed = Duration.zero;
    _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recElapsed += const Duration(seconds: 1));
    });
    setState(() {
      _recording = true;
      _error = null;
    });
  }

  Future<void> _handleAudio(String path) async {
    s.pendingAudio = path; // 先记下来，万一转写失败也不丢
    await Storage.save(s);
    setState(() {
      _transcribing = true;
      _error = null;
    });
    try {
      final text = await Api.transcribe(path);
      if (text.isEmpty) {
        _toast('没听清，麻烦再说一遍。');
      } else {
        await _addAnswer(text);
      }
      s.pendingAudio = null;
      await Storage.save(s);
      File(path).delete().ignore();
    } catch (e) {
      setState(() => _error = '这段话没整理成文字（$e），录音还在，可以点“重试”。');
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  Future<void> _addAnswer(String text) async {
    s.messages.add(ChatMessage(role: 'user', text: text, stage: s.stage));
    await Storage.save(s);
    setState(() {});
    _scrollToEnd();
    await _ask();
  }

  Future<void> _sendTyped() async {
    final t = _textCtrl.text.trim();
    if (t.isEmpty || _busy) return;
    _textCtrl.clear();
    await _stopSpeech();
    await _addAnswer(t);
  }

  Future<void> _retry() async {
    if (s.pendingAudio != null && File(s.pendingAudio!).existsSync()) {
      await _handleAudio(s.pendingAudio!);
    } else {
      s.pendingAudio = null;
      await _ask();
    }
  }

  Future<void> _nextStage() async {
    if (s.stage.isLast || _busy) return;
    await _stopSpeech();
    s.stage = s.stage.next;
    await Storage.save(s);
    await _ask();
  }

  Future<void> _openStory() async {
    await _stopSpeech();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => StoryScreen(session: s)));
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
        _scroll.animateTo(pos, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  // ---------------- 界面 ----------------
  @override
  Widget build(BuildContext context) {
    final canWrite = s.userAnswers >= 3;
    return Scaffold(
      appBar: AppBar(
        title: Text('${s.narrator}的故事'),
        actions: [
          IconButton(
            tooltip: _ttsOn ? '关闭朗读' : '打开朗读',
            icon: Icon(_ttsOn ? Icons.volume_up_rounded : Icons.volume_off_rounded),
            onPressed: () {
              setState(() => _ttsOn = !_ttsOn);
              if (!_ttsOn) _stopSpeech();
            },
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
                  if (_streaming != null)
                    _Bubble(text: _streaming!.isEmpty ? '……' : _streaming!, isUser: false),
                  if (_transcribing) const _Bubble(text: '正在听您说的话……', isUser: true, faded: true),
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
                          onPressed: _busy || _recording ? null : _openStory,
                          icon: const Icon(Icons.auto_stories_rounded),
                          label: const Text('写成故事'),
                        )
                      : OutlinedButton.icon(
                          onPressed: _busy || _recording ? null : _openStory,
                          icon: const Icon(Icons.auto_stories_outlined),
                          label: Text(s.story == null ? '先写成故事看看' : '看故事'),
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
    final label = _recording
        ? '正在听…… ${_recElapsed.inMinutes}:${(_recElapsed.inSeconds % 60).toString().padLeft(2, '0')}  说完再按一下'
        : _transcribing
            ? '正在整理您的话……'
            : _thinking
                ? '正在想下一个问题……'
                : '按一下开始说';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _SideButton(icon: Icons.keyboard_rounded, label: '打字', onTap: _recording ? null : () => setState(() => _typing = true)),
              GestureDetector(
                onTap: _busy ? null : _toggleRecord,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: _recording ? 112 : 100,
                  height: _recording ? 112 : 100,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _busy ? AppColors.line : (_recording ? const Color(0xFFD9442B) : AppColors.accent),
                    boxShadow: _recording
                        ? [BoxShadow(color: const Color(0xFFD9442B).withValues(alpha: 0.35), blurRadius: 24, spreadRadius: 6)]
                        : const [],
                  ),
                  child: _busy
                      ? const Padding(padding: EdgeInsets.all(34), child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white))
                      : Icon(_recording ? Icons.stop_rounded : Icons.mic_rounded, color: Colors.white, size: 52),
                ),
              ),
              _SideButton(
                icon: Icons.skip_next_rounded,
                label: '聊下一段',
                onTap: (s.stage.isLast || _busy || _recording) ? null : _nextStage,
              ),
            ],
          ),
          const SizedBox(height: 10),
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
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.line)),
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
  final bool faded;
  const _Bubble({required this.text, required this.isUser, this.faded = false});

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
        child: Text(
          text,
          style: TextStyle(fontSize: 20, height: 1.55, color: faded ? AppColors.inkSoft : AppColors.ink),
        ),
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
